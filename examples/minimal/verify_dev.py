"""Verify generated minimal/Tasks foreground reloads against owned HTTP workers."""

import argparse
import os
from pathlib import Path
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "examples/tasks"))
from verify_dev import CLI, owned_request, started, wait_log


def available_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def file_snapshot(root):
    return {str(path.relative_to(root)): path.read_bytes()
            for path in root.rglob("*") if path.is_file()}


def register_catalog(project, cli):
    initial = file_snapshot(project)
    fields = ["generate-handler", "--name", "catalog"]
    preview = subprocess.run([*cli, *fields], check=True, capture_output=True, timeout=10)
    output = project / "catalog.mbt"
    subprocess.run([*cli, *fields, "--output", str(output)], check=True, capture_output=True, timeout=10)
    assert preview.stdout == output.read_bytes()
    assert file_snapshot(project) == {**initial, output.name: preview.stdout}
    assert b"inside minimal_app() in main.mbt" in preview.stderr
    assert b"Return register_catalog(app) as the final expression" in preview.stderr
    entry = project / "main.mbt"
    original = entry.read_bytes()
    builder = b"  @web.App::new()\n"
    end = b"}\n\n///|\nasync fn main"
    assert original.count(builder) == original.count(end) == 1
    composed = original.replace(builder, b"  let app = @web.App::new()\n")
    entry.write_bytes(composed.replace(end, b"  register_catalog(app)\n" + end))
    (project / "catalog_wbtest.mbt").write_text(r'''///|
async test "generated catalog route is visible to TestKit" {
  let response = @testkit.TestRequest::new(@http.Get, "/catalog/7").send(minimal_app())
  assert_eq(response.status(), 200)
  assert_eq(response.text(), "{\"id\":\"7\",\"resource\":\"catalog\"}")
}
''', encoding="utf-8")
    return output.name


def verify_generated_test(project, target, *, count):
    result = subprocess.run(
        ["moon", "test", ".", "--target", "native", "--frozen", "--deny-warn", "--target-dir", str(target)],
        cwd=project, capture_output=True, text=True, timeout=50,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert f"Total tests: {count}, passed: {count}, failed: 0." in result.stdout
    print(f"verified actual generated TestKit routes ({count}/{count})")


def format_workspace(project, scratch, profile, cli):
    work = project / "moon.work"
    original = work.read_bytes()
    with tempfile.TemporaryDirectory(dir=scratch) as target:
        result = subprocess.run(
            ["moon", "fmt", "--target-dir", target], cwd=project,
            capture_output=True, text=True, timeout=50,
        )
        assert result.returncode == 0, result.stdout + result.stderr
    formatted = work.read_bytes()
    assert formatted != original and formatted.endswith(b",\n]\n")
    if profile == "tasks":
        before = file_snapshot(project)
        checked = subprocess.run([*cli, "tasks-check", str(project), "--command-plan"],
                                 capture_output=True, text=True, timeout=5)
        assert checked.returncode == 0, checked.stdout + checked.stderr
        assert file_snapshot(project) == before
    print(f"verified actual Moon formatting of the generated {profile} workspace")


def check(profile, scratch, *, generated_handler=False, formatted_workspace=False, auto_starter=False):
    cli = CLI
    if formatted_workspace:
        # Moon fmt formats the entire workspace, not just the generated app.
        # Keep the paired source checkout disposable too.
        checkout = scratch / "checkout"
        shutil.copytree(ROOT, checkout, ignore=shutil.ignore_patterns(
            ".git", "_build", "_target", ".mooncakes", "__pycache__", ".local-token", "*.sqlite3*",
        ))
        cli = [sys.executable, "-B", str(checkout / "scripts/shanhai.py")]
    project = scratch / ("service-" + profile)
    subprocess.run([*cli, "new", str(project), "--starter", profile], check=True,
                   capture_output=True, timeout=10)
    handler = register_catalog(project, cli) if generated_handler else None
    if formatted_workspace:
        format_workspace(project, scratch, profile, cli)
    if profile == "minimal":
        assert "moon test . --target native --frozen" in (project / "README.md").read_text()
        # Moon build artifacts stay outside the generated workspace.
        with tempfile.TemporaryDirectory(dir=scratch) as build:
            verify_generated_test(project, Path(build), count=2 if handler else 1)
    before = file_snapshot(project)
    port = available_port()
    log = scratch / (profile + ".log")
    flags = ["--starter", "minimal"] if profile == "minimal" else []
    if flags:
        line, = (line for line in before["README.md"].decode("utf-8").splitlines()
                 if " dev . " in line)
        command = shlex.split(line)
        assert command[2:] == ["dev", ".", *flags, "--port", "8080"]
        command[-1] = str(port)  # choose an unused fixture port
        if auto_starter:
            del command[4:6]  # omit only the explicit --starter minimal option
        cwd = project
    else:
        command = [*cli, "dev", str(project), "--port", str(port)]
        cwd = scratch
    with log.open("wb") as output:
        process = subprocess.Popen(
            command, cwd=cwd, stdin=subprocess.DEVNULL, stdout=output, stderr=output,
            env=dict(os.environ, TMPDIR=str(scratch)),
        )
        try:
            first = wait_log(process, log, started, 50)
            source = "main.mbt" if flags else "cmd/main/routes.mbt"
            route = "/" if flags else "/livez"
            original = b"hello from local/service-minimal" if flags else b"ok"
            update = b"reloaded owned service"
            status, _, _, body = owned_request(process, first, port, "GET", route)
            assert (status, body) == (200, original)
            if handler is not None:
                source, route = handler, "/catalog/7"
                status, media, _, body = owned_request(process, first, port, "GET", route)
                assert (status, media, body) == (200, "application/json", b'{"id":"7","resource":"catalog"}')
                original, update = b"catalog", b"reloaded catalog"
            changed = before[source].replace(b'"' + original + b'"', b'"' + update + b'"', 1)
            assert changed != before[source]
            (project / source).write_bytes(changed)
            second = wait_log(process, log, lambda content: started(content, first), 50)
            status, _, _, body = owned_request(process, second, port, "GET", route)
            expected = b'{"id":"7","resource":"reloaded catalog"}' if handler is not None else update
            assert (status, body) == (200, expected)
            if handler is not None:
                status, _, _, body = owned_request(process, second, port, "GET", "/")
                assert (status, body) == (200, b"hello from local/service-minimal")
            assert not Path(f"/proc/{first}").exists()
            assert file_snapshot(project) == {**before, source: changed}
            session, = scratch.glob("shanhai-dev-*")
            if flags:
                assert not list(session.glob("token"))
                assert not list(session.glob("*.sqlite3*"))
                assert "token file" not in log.read_text()
            else:
                assert (session / "token").is_file()
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGTERM)
            assert process.wait(timeout=10) == 0
    assert not Path(f"/proc/{second}").exists()
    assert not list(scratch.glob("shanhai-dev-*"))
    with socket.socket() as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("127.0.0.1", port))
    flow = "minimal handler export and" if generated_handler else profile
    if auto_starter:
        print("verified omitted --starter selects the minimal runtime without token or database")
    print(f"verified generated {flow} dev reload, exact HTTP and owned cleanup")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--profile", choices=("minimal", "tasks"), default="minimal")
    parser.add_argument("--generated-handler", action="store_true")
    parser.add_argument("--auto-starter", action="store_true",
                        help="omit --starter when launching a generated minimal fixture")
    parser.add_argument("--formatted-workspace", action="store_true")
    args = parser.parse_args()
    if args.auto_starter and args.profile != "minimal":
        parser.error("--auto-starter requires the minimal profile")
    if args.generated_handler and args.profile != "minimal":
        parser.error("--generated-handler requires the minimal profile")
    with tempfile.TemporaryDirectory(prefix="shanhai-dev-starter-") as directory:
        check(args.profile, Path(directory), generated_handler=args.generated_handler,
              formatted_workspace=args.formatted_workspace, auto_starter=args.auto_starter)
