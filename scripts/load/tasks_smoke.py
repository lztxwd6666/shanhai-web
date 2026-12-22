#!/usr/bin/env python3
"""Generate a downstream project, test it, then exercise its release binary."""
import argparse
import http.client
import json
import os
import signal
import subprocess
import tempfile
from contextlib import contextmanager
from pathlib import Path

from common import free_port, repo_root, wait_for_port

HOST = "127.0.0.1"


def build(project):
    create = ["sh", str(repo_root() / "scripts/new-project.sh"), str(project)]
    subprocess.run(create, check=True)
    token = project / ".local-token"
    assert token.stat().st_mode & 0o077 == 0, "development token must be private"
    for ignore in (".gitignore", ".moonignore", ".dockerignore"):
        assert token.name in (project / ignore).read_text().splitlines()
    original = token.read_bytes()
    again = subprocess.run(create, capture_output=True)
    assert again.returncode != 0 and token.read_bytes() == original, "overwrote project"
    for args in [
        ["fmt", "cmd/main", "--check"],
        ["check", "cmd/main", "--target", "native", "--deny-warn"],
        ["test", "cmd/main", "--target", "native"],
        ["build", "cmd/main", "--target", "native", "--release"],
    ]:
        subprocess.run(["moon", *args], cwd=project, check=True, timeout=300)
    (binary,) = (project / "_build/native/release/build").rglob("main.exe")
    return binary, token.read_text().strip()


@contextmanager
def running(project, binary, env, *, access_logs=None):
    port = int(env["SHANHAI_PORT"])
    proc = subprocess.Popen([binary], cwd=project, env=env, stdout=subprocess.PIPE)
    try:
        wait_for_port(HOST, port, proc)
        yield
        assert proc.poll() is None, "server exited unexpectedly"
    finally:
        proc.terminate()
        try:
            logs, _ = proc.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise
    assert proc.returncode in (0, -signal.SIGTERM, 128 + signal.SIGTERM)
    assert env["TASKS_TOKEN"].encode() not in logs
    if access_logs is not None:
        assert len(logs) <= 4096, "unexpectedly large probe log"
        access_logs.extend(json.loads(line) for line in logs.splitlines())
        entries = access_logs
    else:
        entries = (json.loads(line) for line in logs.splitlines())
    assert any(entry["status"] == 200 for entry in entries)


def check_probe_request_logs(project):
    subprocess.run(
        ["sh", repo_root() / "scripts/new-project.sh", project], check=True,
    )
    subprocess.run(
        ["moon", "build", "cmd/main", "--target", "native", "--release", "--frozen", "--deny-warn"],
        cwd=project, check=True, timeout=300,
    )
    (binary,) = (project / "_build/native/release/build").rglob("main.exe")
    port = free_port(HOST)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("TASKS_", "SHANHAI_"))}
    env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port),
               TASKS_TOKEN=(project / ".local-token").read_text().strip())
    logs = []
    ids = {}
    with running(project, binary, env, access_logs=logs):
        conn = http.client.HTTPConnection(HOST, port, timeout=2)
        try:
            for path, body in (("/livez", b"ok"), ("/readyz", b"ready")):
                conn.request("GET", path)
                with conn.getresponse() as response:
                    assert (response.version, response.status, response.read(16)) == (11, 200, body)
                    assert [value for name, value in response.getheaders()
                            if name.lower() == "cache-control"] == ["no-store"]
                    values = [value for key, value in response.getheaders()
                              if key.lower() == "x-request-id"]
                    assert len(values) == 1 and values[0], path
                    ids[path] = values[0]
        finally:
            conn.close()
    assert len(set(ids.values())) == 2, "health requests shared one ID"
    for path, request_id in ids.items():
        matching = [entry for entry in logs if entry.get("request_id") == request_id]
        assert [(entry["method"], entry["path"], entry["status"]) for entry in matching] == [
            ("GET", path, 200),
        ], f"expected one matching access record for {path}"
    print("Tasks starter: both health response IDs correlate with their JSON access records")


def check_filtered_pages(request, tasks):
    first, completed, last = [
        {"title": title, "done": done}
        for title, done in (("Draft the plan", False), ("Review the API", True), ("Ship the release", False))
    ]
    saved = []
    for payload in (first, completed, last):
        task = request("POST", tasks, 201, payload)
        assert task == {"id": task["id"], **payload}, task
        saved.append(task)
    first, completed, last = saved
    assert int(first["id"]) < int(completed["id"]) < int(last["id"]), saved
    assert request("GET", tasks, 200) == saved
    assert request("GET", tasks + "?limit=1&offset=1", 200) == [completed]
    assert request("GET", tasks + "?done=false&limit=1&offset=0", 200) == [first]
    assert request("GET", tasks + "?done=false&limit=1&offset=1", 200) == [last]
    assert request("GET", tasks + "?done=false&limit=1&offset=2", 200) == []
    assert request("GET", tasks + "?done=true&limit=1&offset=0", 200) == [completed]


def smoke(project):
    binary, token = build(project)
    port = free_port(HOST)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("TASKS_", "SHANHAI_"))}
    env.update(SHANHAI_HOST=HOST, SHANHAI_PORT=str(port), TASKS_TOKEN=token)
    for key, value in [
        ("TASKS_TOKEN", ""),
        ("TASKS_TOKEN", "Z" * 64),
        ("SHANHAI_PORT", "0"),
        ("TASKS_DB", ""),
    ]:
        bad = subprocess.run([binary], cwd=project, env={**env, key: value},
                             capture_output=True, timeout=5)
        assert bad.returncode == 1 and key.encode() in bad.stderr, key

    def request(method, path, expected, body=None, *, auth=True, media="application/json", check_id=True):
        headers = {"Content-Type": media}
        if auth:
            headers["Authorization"] = f"Bearer {token}"
        if isinstance(body, dict):
            body = json.dumps(body, ensure_ascii=False).encode()
        conn = http.client.HTTPConnection(HOST, port, timeout=5)
        try:
            conn.request(method, path, body=body, headers=headers)
            res = conn.getresponse()
            data = res.read()
            assert res.status == expected, (method, path, res.status, data[:200])
            request_ids = [value for key, value in res.getheaders()
                           if key.lower() == "x-request-id"]
            if check_id:
                assert len(request_ids) == 1 and request_ids[0], (method, path)
            if expected == 401:
                assert res.getheader("WWW-Authenticate") == "Bearer"
            payload = json.loads(data) if res.getheader("Content-Type") == "application/json" else data
            if expected == 201:
                assert res.getheader("Location") == f"/api/tasks/{payload['id']}"
                assert res.getheader("X-Content-Type-Options") == "nosniff"
            return payload
        finally:
            conn.close()

    tasks = "/api/tasks"
    first = tasks + "/1"
    new = {"title": "Ship 山海's API", "done": False}
    saved = {"id": "1", **new}
    with running(project, binary, env):
        # A failed bind must not look like a successful deploy.
        collision = subprocess.run([binary], cwd=project, env=env,
                                   capture_output=True, timeout=5)
        assert collision.returncode == 1 and b"bind" in collision.stderr
        request("GET", "/livez", 200, auth=False)
        request("GET", "/readyz", 200, auth=False)
        request("GET", tasks, 401, auth=False)
        request("POST", tasks, 415, new, media="text/plain")
        request("POST", tasks, 400, b"{")
        request("POST", tasks, 400, {"title": "missing done"})
        # The driver rejects this before application middleware runs.
        request("POST", tasks, 413, b"x" * 4097, check_id=False)
        invalid = request("POST", tasks, 422, {**new, "title": "  "})
        assert invalid["errors"][0]["path"] == "/title"
        assert request("POST", tasks, 201, new) == saved
        request("GET", tasks + "?limit=101", 400)
        request("GET", tasks + "?limit=1&limit=2", 400)
        request("GET", tasks + "/invalid", 400)
        assert request("GET", tasks + "?limit=1&offset=0", 200) == [saved]
        assert request("GET", tasks + "?offset=1", 200) == []
        assert request("GET", tasks + "?done=false&limit=1", 200) == [saved]
        assert request("GET", tasks + "?done=true", 200) == []
        request("GET", tasks + "?done=true&done=false", 400)
        request("PUT", first, 204, {**new, "done": True})

    # A second OS process must see committed writes and reuse the same schema.
    with running(project, binary, env):
        assert request("GET", first, 200) == {**saved, "done": True}
        assert request("GET", tasks + "?done=true", 200) == [{**saved, "done": True}]
        assert request("GET", tasks + "?done=false", 200) == []
        request("DELETE", first, 204)
        request("GET", first, 404)
        assert request("GET", tasks, 200) == []
        check_filtered_pages(request, tasks)
    print("Tasks starter: downstream build, HTTP CRUD, restart and filtered pagination passed")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Smoke checks require Python assertions (do not use -O)")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--probe-logs-only", action="store_true",
                        help="verify only liveness/readiness correlation on owned loopback")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="shanhai-tasks-") as directory:
        if args.probe_logs_only:
            check_probe_request_logs(Path(directory) / "my-api")
            raise SystemExit(0)
        minimal = Path(directory) / "minimal"
        subprocess.run(
            ["sh", repo_root() / "scripts/new-project.sh", minimal, "my/service"],
            check=True,
        )
        subprocess.run(["moon", "fmt", ".", "--check"], cwd=minimal, check=True)
        subprocess.run(
            ["moon", "check", ".", "--target", "native", "--deny-warn"],
            cwd=minimal,
            check=True,
        )
        smoke(Path(directory) / "my-api")
