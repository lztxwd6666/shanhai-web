"""Rehearse replacing, not duplicating, the generated minimal users route."""

from pathlib import Path
import socket
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/scaffold"))
sys.dont_write_bytecode = True
from verify_listener_profile import build_executable, check, get, port, run

CLI = [sys.executable, "-B", str(ROOT / "scripts/shanhai.py")]
BUILTIN = b'''  .try_get("/users/{id}", req => {
    @web.Response::json({
      "id": req.param("id").unwrap_or(""),
      "greeting": "welcome",
    })
  })
'''


def verify_tests(project, target):
    report = check(run(["moon", "test", ".", "--target", "native", "--frozen",
                        "--deny-warn", "--target-dir", str(target)], project))
    assert b"Total tests: 1, passed: 1, failed: 0." in report


def build(project, target):
    report = check(run(["moon", "build", ".", "--target", "native", "--frozen",
                        "--deny-warn", "--output-json", "--target-dir", str(target)], project))
    return build_executable(report, target, "local/service-minimal", package=".")


def check_duplicate(project, scratch):
    """Show the actual launch failure that a passing old route test can miss."""
    verify_tests(project, scratch / "duplicate-tests")
    binary = build(project, scratch / "duplicate-build")
    chosen = port()
    env = {"SHANHAI_HOST": "127.0.0.1", "SHANHAI_PORT": str(chosen)}
    preflight = run([binary, "--check-config"], project, env, timeout=4)
    assert (preflight.returncode, preflight.stdout, preflight.stderr) == (
        0, b"minimal: environment configuration accepted\n", b"",
    ), preflight.stderr
    failed = run([binary], project, env, timeout=4)
    assert failed.returncode == 1 and not failed.stdout, failed
    assert b"unreachable route registrations: GET /users/{id} is unreachable" in failed.stderr, failed.stderr
    # No listener opened by the rejected executable.
    with socket.socket() as reserve:
        reserve.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        reserve.bind(("127.0.0.1", chosen))
    print("PASS: duplicate users route passes old TestKit and listener preflight but startup refuses it")


def verify(scratch):
    project = scratch / "service-minimal"
    check(run([*CLI, "new", "--starter", "minimal", str(project)], scratch))
    fields = ["generate-handler", "--name", "users"]
    preview = check(run([*CLI, *fields], project))
    output = project / "users.mbt"
    check(run([*CLI, *fields, "--output", output], project))
    assert output.read_bytes() == preview

    entry = project / "main.mbt"
    original = entry.read_bytes()
    builder = b"  @web.App::new()\n"
    end = b"}\n\n///|\nasync fn main"
    assert original.count(builder) == original.count(end) == original.count(BUILTIN) == 1
    attached = original.replace(builder, b"  let app = @web.App::new()\n")
    attached = attached.replace(end, b"  register_users(app)\n" + end)
    entry.write_bytes(attached)
    check_duplicate(project, scratch)

    # Follow the replacement recipe: remove just the existing registration,
    # then update its original TestKit expectation to the generated response.
    entry.write_bytes(attached.replace(BUILTIN, b"", 1))
    test = project / "app_wbtest.mbt"
    old = rb'{\"id\":\"7\",\"greeting\":\"welcome\"}'
    new = rb'{\"id\":\"7\",\"resource\":\"users\"}'
    source = test.read_bytes()
    assert source.count(old) == 1
    test.write_bytes(source.replace(old, new, 1))
    verify_tests(project, scratch / "replacement-tests")
    binary = build(project, scratch / "replacement-build")
    chosen = port()
    env = {"SHANHAI_HOST": "127.0.0.1", "SHANHAI_PORT": str(chosen)}
    get(binary, [], project, env, chosen, "/users/7", b'{"id":"7","resource":"users"}')
    get(binary, [], project, env, chosen, "/", b"hello from local/service-minimal")
    with socket.socket() as reserve:
        reserve.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        reserve.bind(("127.0.0.1", chosen))
    print("PASS: replacing only the built-in registration and expectation yields exact TestKit and owned HTTP")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="shanhai-replace-users-") as directory:
        verify(Path(directory))
