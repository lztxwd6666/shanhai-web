"""Run the generated dev command and verify its owned IPv4 Tasks service."""

import argparse
import http.client
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
sys.dont_write_bytecode = True
from dev_process import owns_socket

CLI = [sys.executable, "-B", str(ROOT / "scripts/shanhai.py")]
STARTED = re.compile(r"dev: listening on http://127\.0\.0\.1:(\d+) \(pid (\d+)\)")
ORIGINAL = '@web.Response::text("ok")'


def is_child(process, child):
    try:
        status = Path(f"/proc/{child}/status").read_text(encoding="ascii")
    except FileNotFoundError:
        return False
    return any(
        row.split() == ["PPid:", str(process.pid)] for row in status.splitlines()
    )


def wait_log(process, log, find, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        contents = log.read_text(encoding="utf-8", errors="replace")
        found = find(contents)
        if found is not None:
            return found
        if process.poll() is not None:
            raise RuntimeError(f"foreground dev exited with {process.returncode}: {contents[-2000:]}")
        time.sleep(0.05)
    raise RuntimeError(f"foreground dev did not reach its expected state: {contents[-2000:]}")


def started(text, previous=None):
    for _, pid in STARTED.findall(text):
        child = int(pid)
        if child != previous:
            return child
    return None


def owned_request(process, child, port, method, path, *, token=None, payload=None):
    headers = {"Connection": "close"}
    body = None
    if token is not None:
        headers["Authorization"] = "Bearer " + token
    if payload is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(payload).encode("utf-8")
    if not is_child(process, child) or not owns_socket(child, port, "0A"):
        raise RuntimeError("refusing to connect without verified child listener ownership")
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        client.connect()
        peer_port = client.sock.getsockname()[1]
        deadline = time.monotonic() + 1
        while time.monotonic() < deadline:
            if owns_socket(child, port, "01", peer=peer_port):
                break
            time.sleep(0.025)
        else:
            raise RuntimeError("refusing to send a request to an unverified accepted socket")
        client.request(method, path, body=body, headers=headers)
        with client.getresponse() as response:
            if response.version != 11:
                raise RuntimeError("expected owned HTTP/1.1 Tasks response")
            data = response.read(1025)
            if len(data) > 1024:
                raise RuntimeError("owned Tasks response exceeded fixture limit")
            return response.status, response.getheader("Content-Type"), response.getheader("Location"), data
    finally:
        client.close()


def owned_get(process, child, port, expected, media_expected='text/plain; charset=utf-8'):
    status, media, _, data = owned_request(process, child, port, "GET", "/livez")
    if (status, media, data) != (200, media_expected, expected):
        raise RuntimeError("unexpected owned liveness response")


def create_task(process, child, port, token):
    fields = {"title": "keep across reload", "done": False}
    status, media, location, data = owned_request(
        process, child, port, "POST", "/api/tasks", token=token, payload=fields,
    )
    if status != 201 or media != "application/json":
        raise RuntimeError(f"owned worker did not create the task: {status}")
    created = json.loads(data)
    task_id = created.get("id")
    if not isinstance(task_id, str) or not re.fullmatch(r"[1-9][0-9]*", task_id):
        raise RuntimeError("owned worker returned an unexpected task ID")
    if location != "/api/tasks/" + task_id or created != {**fields, "id": task_id}:
        raise RuntimeError("owned worker returned a different created task")
    return location, created


def check_task(process, child, port, token, location, created):
    status, media, _, data = owned_request(
        process, child, port, "GET", location, token=token,
    )
    if status != 200 or media != "application/json" or json.loads(data) != created:
        raise RuntimeError(f"owned worker did not return the original task: {status}")


def run_done_patch(process, log, _helper, port, temporary, first_body):
    child = wait_log(process, log, started, 55)
    owned_get(process, child, port, first_body)
    token = temporary_token(log, temporary)
    location, created = create_task(process, child, port, token)
    newer = {"title": "newer title", "done": False}
    status, _, _, body = owned_request(
        process, child, port, "PUT", location, token=token, payload=newer,
    )
    assert (status, body) == (204, b"")
    for _ in range(2):
        status, _, _, body = owned_request(
            process, child, port, "PATCH", location, token=token, payload={"done": True},
        )
        assert (status, body) == (204, b"")
        check_task(process, child, port, token, location,
                   {"id": created["id"], **newer, "done": True})
    return token


def run_cursor_pages(process, log, _helper, port, temporary, first_body):
    child = wait_log(process, log, started, 55)
    owned_get(process, child, port, first_body)
    token = temporary_token(log, temporary)
    tasks = [create_task(process, child, port, token) for _ in range(3)]

    def page(query, expected):
        status, media, _, body = owned_request(
            process, child, port, "GET", "/api/tasks?" + query, token=token,
        )
        assert (status, media, json.loads(body)) == (200, "application/json", expected)

    first, second, third = [entry for _, entry in tasks]
    page("done=false&limit=1", [first])
    page("done=false&limit=1&offset=1", [second])
    status, _, _, body = owned_request(
        process, child, port, "PATCH", tasks[0][0], token=token, payload={"done": True},
    )
    assert (status, body) == (204, b"")
    page("done=false&limit=1&after_id=" + first["id"], [second])
    page("done=false&limit=1&after_id=" + second["id"], [third])
    page("done=false&limit=1&after_id=" + third["id"], [])
    page("done=false&limit=1&offset=1", [third])
    return token


def source_helper(project):
    routes = project / "cmd/main/routes.mbt"
    original = routes.read_text(encoding="utf-8")
    if original.count(ORIGINAL) != 1:
        raise RuntimeError("the generated Tasks liveness route has changed")
    routes.write_text(
        original.replace(ORIGINAL, "@web.Response::text(live_text())"), encoding="utf-8",
    )
    helper = routes.with_name("live_text.mbt")
    helper.write_text('fn live_text() -> String { "ok" }\n', encoding="utf-8")
    return helper


def recover_startup(process, log, helper, port, temporary, previous, token, location, created):
    routes = helper.with_name("routes.mbt")
    original = routes.read_text(encoding="utf-8")
    signature = "fn routes(conn : @db.Conn, token : String) -> @web.App raise {"
    if original.count(signature) != 1:
        raise RuntimeError("expected the generated Tasks route factory")
    offset = len(log.read_text(encoding="utf-8"))
    routes.write_text(original.replace(signature, signature + (
        '\n  if token.length() > 0 { raise Failure("fixture startup refusal") }'
    )), encoding="utf-8")
    failure = wait_log(
        process, log,
        lambda text: re.search(
            r"dev: replacement startup failed; waiting for the next saved revision: "
            r"pid (\d+): Tasks process exited before listening \(status 1\)", text[offset:],
        ),
        55,
    )
    if (process.poll() is not None or is_child(process, int(failure[1]))
            or is_child(process, previous)):
        raise RuntimeError("startup failure did not leave an idle supervisor")
    assert temporary_token(log, temporary) == token
    routes.write_text(original, encoding="utf-8")
    helper.write_text('fn live_text() -> String { "recovered" }\n', encoding="utf-8")
    current = wait_log(process, log, lambda text: started(text[offset:], previous), 55)
    owned_get(process, current, port, b"recovered")
    check_task(process, current, port, token, location, created)


def run_edits(process, log, helper, port, temporary, first_body, *, recover=True):
    old = wait_log(process, log, started, 55)
    owned_get(process, old, port, first_body)
    token = temporary_token(log, temporary)
    location, created = create_task(process, old, port, token)
    helper.write_text("fn live_text() -> String { 42 }\n", encoding="utf-8")
    wait_log(
        process, log,
        lambda text: True if ("dev: build failed; keeping last good server:" in text
                              and "Expr Type Mismatch" in text) else None,
        50,
    )
    diagnostic = log.read_text(encoding="utf-8")
    if not re.search(re.escape(str(helper)) + r":1:\d+[^\n]*Expr Type Mismatch", diagnostic):
        raise RuntimeError("compiler diagnostic did not identify the original helper source and line")
    owned_get(process, old, port, first_body)
    check_task(process, old, port, token, location, created)

    helper.write_text('fn live_text() -> String { "reloaded" }\n', encoding="utf-8")
    new = wait_log(process, log, lambda text: started(text, old), 55)
    owned_get(process, new, port, b"reloaded")
    if is_child(process, old):
        raise RuntimeError("old server remained a child after replacement")
    check_task(process, new, port, token, location, created)
    if recover:
        recover_startup(process, log, helper, port, temporary, new, token, location, created)
    return token


def run_diagnostic_path(process, log, helper, port, temporary, first_body):
    return run_edits(process, log, helper, port, temporary, first_body, recover=False)


def run_graceful_stop(process, log, helper, port, temporary, first_body):
    old = wait_log(process, log, started, 55)
    owned_get(process, old, port, first_body)
    token = temporary_token(log, temporary)
    location, created = create_task(process, old, port, token)
    offset = len(log.read_text(encoding="utf-8"))
    if process.poll() is not None or not is_child(process, old) or not owns_socket(old, port, "0A"):
        raise RuntimeError("refusing to signal a worker without verified ownership")
    os.kill(old, signal.SIGTERM)
    wait_log(
        process, log,
        lambda text: re.search(r"dev: Tasks process exited \(status (0|-15)\); waiting for the next saved revision", text[offset:]),
        8,
    )
    if is_child(process, old):
        raise RuntimeError("stopped worker remained a child")
    time.sleep(0.8)  # More than two watch intervals with unchanged inputs.
    if process.poll() is not None or STARTED.search(log.read_text(encoding="utf-8")[offset:]):
        raise RuntimeError("supervisor stopped or restarted unchanged source")
    assert temporary_token(log, temporary) == token
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as released:
        released.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        released.bind(("127.0.0.1", port))
    offset = len(log.read_text(encoding="utf-8"))
    helper.write_text('fn live_text() -> String { "recovered" }\n', encoding="utf-8")
    new = wait_log(process, log, lambda text: started(text[offset:], old), 55)
    owned_get(process, new, port, b"recovered")
    check_task(process, new, port, token, location, created)
    assert temporary_token(log, temporary) == token
    return token


def run_template_import(process, log, helper, port, temporary, first_body, *, with_sse=False):
    old = wait_log(process, log, started, 55)
    owned_get(process, old, port, first_body)
    token = temporary_token(log, temporary)
    location, created = create_task(process, old, port, token)
    package = helper.parent / "moon.pkg"
    manifest = helper.parents[2] / "moon.mod"
    routes = helper.with_name("routes.mbt")
    original_manifest = manifest.read_bytes()
    anchor = b'  "lztxwd6666/shanhai-web/server",\n  "lztxwd6666/shanhai-web/validation",\n'
    original = package.read_bytes()
    assert original.count(anchor) == 1
    additions = b'  "lztxwd6666/shanhai-web/template",\n'
    if with_sse:
        additions = b'  "lztxwd6666/shanhai-web/sse",\n' + additions
    server, validation = anchor.splitlines(keepends=True)
    updated = original.replace(anchor, server + additions + validation, 1)
    offset = len(log.read_text(encoding="utf-8"))
    package.write_bytes(updated)
    edited_routes = routes.read_text(encoding="utf-8").replace(
        "@web.Response::text(live_text())", "@web.Response::html(live_text())",
    )
    if with_sse:
        hook = '    .try_get("/readyz", _ => {'
        assert edited_routes.count(hook) == 1
        edited_routes = edited_routes.replace(hook, (
            '    .try_get("/events", _ => @sse.response(async fn(stream) {\n'
            '      stream.send(@sse.Event::new(id="1", data="ready"))\n'
            '    }), streaming=true)\n'
        ) + hook, 1)
    routes.write_text(edited_routes, encoding="utf-8")
    helper.write_text(
        'fn live_text() -> String { @template.Template::new(['
        '@template.Piece::Text("<p>Hello "), @template.Piece::Value("A & B"), '
        '@template.Piece::Text("</p>")]).render() }\n',
        encoding="utf-8",
    )

    def newly_started(text):
        suffix = text[offset:]
        if "dev: build failed;" in suffix:
            raise RuntimeError("first-party import edit was rejected: " + suffix[-1500:])
        return started(suffix, old)

    new = wait_log(process, log, newly_started, 55)
    owned_get(process, new, port, b"<p>Hello A &amp; B</p>", "text/html; charset=utf-8")
    if with_sse:
        status, media, _, body = owned_request(process, new, port, "GET", "/events")
        assert (status, media, body) == (200, "text/event-stream",
                                        b"id: 1\ndata: ready\n\n")
    check_task(process, new, port, token, location, created)
    assert temporary_token(log, temporary) == token
    assert package.read_bytes() == updated and manifest.read_bytes() == original_manifest
    subprocess.run([*CLI, "tasks-check", str(helper.parents[2])],
                   cwd=ROOT, check=True, capture_output=True, timeout=5)
    subprocess.run(["moon", "check", "cmd/main", "--target", "native", "--frozen", "--deny-warn"],
                   cwd=helper.parents[2], check=True, capture_output=True, timeout=45)
    assert package.read_bytes() == updated and manifest.read_bytes() == original_manifest
    return token


def run_combined_imports(process, log, helper, port, temporary, first_body):
    return run_template_import(process, log, helper, port, temporary, first_body, with_sse=True)


def development_command(project, cwd):
    generated = subprocess.run(
        [*CLI, "new", str(project)], cwd=cwd, check=True, capture_output=True, text=True, timeout=5,
    )
    command = shlex.split(generated.stdout.splitlines()[-1])
    expected = ["python3", str(ROOT / "scripts/shanhai.py"), "dev", str(project), "--port", "8080"]
    if command != expected:
        raise RuntimeError("new did not print a copyable absolute dev command")
    return command


def temporary_token(log, temporary):
    prefix = "dev: disposable development token file: "
    for line in log.read_text(encoding="utf-8").splitlines():
        if line.startswith(prefix):
            token_file = Path(line.removeprefix(prefix))
            if (
                token_file.name != "token" or token_file.parent.parent != temporary
                or token_file.is_symlink() or not token_file.resolve().is_relative_to(temporary)
            ):
                raise RuntimeError("dev token path is not in this fixture's temporary directory")
            info = token_file.stat()
            if not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o600 or info.st_size != 65:
                raise RuntimeError("development token is not a private temporary file")
            return token_file.read_text(encoding="ascii").strip()
    raise RuntimeError("dev did not report its temporary token file")


def relative_moon(cwd, environment):
    moon = shutil.which("moon")
    if moon is None:
        raise RuntimeError("the local fixture requires moon on PATH")
    (cwd / "toolchain bin").symlink_to(Path(moon).absolute().parent, target_is_directory=True)
    path = os.environ.get("PATH", os.defpath).split(os.pathsep)
    remaining = [entry for entry in path if not shutil.which("moon", path=entry or ".")]
    environment["PATH"] = os.pathsep.join(["./toolchain bin", *remaining])
    if home := os.environ.get("MOON_HOME"):
        (cwd / "toolchain home").symlink_to(Path(home).absolute(), target_is_directory=True)
        environment["MOON_HOME"] = "./toolchain home"
    subprocess.run(["moon", "--version"], cwd=cwd, env=environment, check=True,
                   capture_output=True, timeout=5)


def gate_first_build(cwd, environment):
    """Signal when staging is done and wait until the fixture saves a new revision."""
    gate = cwd / "build gate"
    gate.mkdir()
    marker = gate / "entered"
    release = gate / "release"
    real = cwd / "toolchain bin" / "moon"
    wrapper = gate / "moon"
    wrapper.write_text(
        "#!/bin/sh\n"
        f'if [ "$1" = build ] && [ ! -e {shlex.quote(str(marker))} ]; then\n'
        f"  touch {shlex.quote(str(marker))}\n"
        "  i=0\n"
        f"  until [ -f {shlex.quote(str(release))} ]; do\n"
        '    [ "$i" -lt 100 ] || exit 1\n'
        "    i=$((i + 1)); sleep 0.05\n"
        "  done\n"
        "fi\n"
        f'exec {shlex.quote(str(real))} "$@"\n',
        encoding="utf-8",
    )
    wrapper.chmod(0o700)
    environment["PATH"] = "./build gate" + os.pathsep + environment["PATH"]
    return marker, release


def save_while_building(process, log, helper, marker, release):
    wait_log(process, log, lambda _: True if marker.exists() else None, 5)
    helper.write_text('fn live_text() -> String { "first edit" }\n', encoding="utf-8")
    release.touch()
    return b"first edit"


def check_stopped(process, temporary, port):
    if process.returncode != 0 or list(temporary.iterdir()):
        raise RuntimeError("foreground dev did not cleanly tear down owned resources")
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as released:
        released.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        released.bind(("127.0.0.1", port))


def check_fresh_session(command, cwd, environment, log, temporary, port, previous_token,
                        expected_body=b"recovered", expected_media="text/plain; charset=utf-8"):
    with log.open("wb") as output:
        process = subprocess.Popen(command, cwd=cwd, env=environment, stdout=output, stderr=output)
        try:
            child = wait_log(process, log, started, 55)
            owned_get(process, child, port, expected_body, expected_media)
            token = temporary_token(log, temporary)
            if token == previous_token:
                raise RuntimeError("a fresh dev session reused the previous token")
            status, media, _, data = owned_request(
                process, child, port, "GET", "/api/tasks", token=token,
            )
            if status != 200 or media != "application/json" or json.loads(data) != []:
                raise RuntimeError("a fresh dev session did not start with an empty Tasks database")
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
                process.wait(timeout=8)
    check_stopped(process, temporary, port)
    if token.encode("ascii") in log.read_bytes():
        raise RuntimeError("the fresh disposable development token was logged")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rename-project", action="store_true",
                        help="also verify a generated directory renamed within its parent")
    parser.add_argument("--save-during-startup", action="store_true",
                        help="save a new revision after the initial build has captured its sources")
    parser.add_argument("--reformat-workspace", action="store_true",
                        help="verify harmless moon.work formatting changes before starting dev")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--ready-worker-stop-only", action="store_true",
                      help="verify owned worker SIGTERM, idle supervisor and recovery after an edit")
    mode.add_argument("--template-import-only", action="store_true",
                      help="verify one supported first-party template import and live HTML render")
    mode.add_argument("--done-patch-only", action="store_true",
                      help="verify an owned generated Tasks partial update preserves the newer title")
    mode.add_argument("--cursor-pages-only", action="store_true",
                      help="verify keyset pagination of changing task completion")
    mode.add_argument("--combined-imports-only", action="store_true",
                      help="verify both canonical first-party imports with live HTML and SSE")
    mode.add_argument("--diagnostic-path-only", action="store_true",
                      help="verify original source location after a normal compilation error and reload")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="shanhai-dev-fixture-") as directory:
        root = Path(directory)
        temporary = root / "temporary with spaces"
        cwd = root / "another directory"
        projects = root / "projects with spaces"
        for folder in (temporary, cwd, projects):
            folder.mkdir()
        project = projects / "owned-tasks"
        log = root / "foreground.log"
        ignored_database = root / "unchanged.sqlite3"
        ignored_database.write_bytes(b"must not be opened or written")
        environment = dict(
            os.environ, TMPDIR=str(temporary), TASKS_DB=str(ignored_database),
            TASKS_TOKEN="unused-fixture", SHANHAI_PORT="0",
        )
        relative_moon(cwd, environment)
        gate = gate_first_build(cwd, environment) if options.save_during_startup else None
        command = development_command(project, cwd)
        if options.rename_project:
            project = project.rename(projects / "renamed-tasks")
            command[3] = str(project)
        if options.reformat_workspace:
            workspace = project / "moon.work"
            original = workspace.read_text(encoding="utf-8")
            formatted = original.replace("members = [", "members  =  [\n  ").replace("]", "\n]")
            if formatted == original:
                raise RuntimeError("fixture did not reformat moon.work")
            workspace.write_text(formatted, encoding="utf-8")
        if options.rename_project or options.reformat_workspace or options.done_patch_only or options.cursor_pages_only:
            subprocess.run([*CLI, "tasks-check", str(project)], cwd=cwd, check=True,
                           capture_output=True, timeout=5)
        helper = source_helper(project)
        docs = project / "docs"
        docs.mkdir()
        if not options.done_patch_only and not options.combined_imports_only and not options.cursor_pages_only:
            for index in range(513):
                (docs / f"chapter-{index:03}.txt").write_text("draft\n", encoding="utf-8")
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as reserve:
            reserve.bind(("127.0.0.1", 0))
            port = reserve.getsockname()[1]
        command[-1] = str(port)
        with log.open("wb") as output:
            process = subprocess.Popen(
                command, cwd=cwd,
                env=environment, stdout=output, stderr=output,
            )
            try:
                first_body = b"ok"
                if gate is not None:
                    first_body = save_while_building(process, log, helper, *gate)
                exercise = (run_cursor_pages if options.cursor_pages_only else
                            run_done_patch if options.done_patch_only else
                            run_combined_imports if options.combined_imports_only else
                            run_template_import if options.template_import_only else
                            run_graceful_stop if options.ready_worker_stop_only else
                            run_diagnostic_path if options.diagnostic_path_only else run_edits)
                token = exercise(process, log, helper, port, temporary, first_body)
                if process.poll() is not None:
                    raise RuntimeError("dev exited before the expected interrupt")
                process.send_signal(signal.SIGINT)
                process.wait(timeout=8)
            finally:
                if process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                    process.wait(timeout=8)
        check_stopped(process, temporary, port)
        if options.done_patch_only or options.cursor_pages_only:
            if list(project.glob("*.sqlite3*")) or ignored_database.read_bytes() != b"must not be opened or written":
                raise RuntimeError("foreground dev did not isolate its database")
            if token.encode("ascii") in log.read_bytes():
                raise RuntimeError("the disposable token was logged")
            print("generated Tasks cursor pages retain unseen tasks after completion changes"
                  if options.cursor_pages_only else
                  "generated Tasks PUT then repeated PATCH preserves the newer title")
            return
        with_template = options.template_import_only or options.combined_imports_only
        fresh_body = (b"<p>Hello A &amp; B</p>" if with_template else
                      b"reloaded" if options.diagnostic_path_only else b"recovered")
        fresh_media = "text/html; charset=utf-8" if with_template else "text/plain; charset=utf-8"
        check_fresh_session(command, cwd, environment, root / "fresh-foreground.log",
                            temporary, port, token, fresh_body, fresh_media)
        if list(project.glob("*.sqlite3*")) or ignored_database.read_bytes() != b"must not be opened or written":
            raise RuntimeError("foreground dev did not isolate its database")
        if token.encode("ascii") in log.read_bytes():
            raise RuntimeError("the disposable development token was logged")
        layout = "Renamed project" if options.rename_project else "Copyable dev command"
        if options.reformat_workspace:
            if workspace.read_text(encoding="utf-8") != formatted:
                raise RuntimeError("dev rewrote the original moon.work")
            layout += ", reformatted workspace"
        startup = ", save during initial build" if gate is not None else ""
        recovery = ("combined canonical template and SSE imports" if options.combined_imports_only else
                    "first-party template import and HTML rendering" if options.template_import_only else
                    "ready-worker stop and next-edit recovery" if options.ready_worker_stop_only else
                    "original compiler location and successful reload" if options.diagnostic_path_only else
                    "reload, recovery after replacement startup failure")
        print(f"{layout}{startup}, {recovery}, in-session task/token retention, and same-port fresh session verified")


if __name__ == "__main__":
    main()
