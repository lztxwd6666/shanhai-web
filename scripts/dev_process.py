"""Bounded process and owned IPv4 listener checks for the foreground dev loop."""

import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time


class DevError(ValueError):
    """The foreground development command could not proceed."""


class StopRequested(Exception):
    """The foreground supervisor received its normal shutdown request."""


class Control:
    def __init__(self):
        self.stopping = False

    def signal(self, _signum, _frame):
        self.stopping = True

    def check(self):
        if self.stopping:
            raise StopRequested()


def stop_child(child: subprocess.Popen) -> None:
    """Stop only a still-running, newly spawned process group and reap its leader."""
    if child.poll() is not None:
        return
    try:
        os.killpg(child.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        child.wait(timeout=3)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        child.wait(timeout=2)


def build_executable(report: bytes, target: Path, module: str, *, package: str = "cmd/main") -> Path:
    expected = module if package == "." else f"{module}/{package}"
    try:
        artifacts = [json.loads(line) for line in report.splitlines()]
        paths = [
            Path(item["path"]).resolve(strict=True)
            for item in artifacts if isinstance(item, dict)
            and item.get("$message_type") == "artifact"
            and item.get("package") == expected
            and item.get("target_backend") == "native"
        ]
    except (TypeError, KeyError, ValueError) as error:
        raise DevError("Moon did not report a valid native executable") from error
    if len(paths) != 1 or not paths[0].is_relative_to(target.resolve()) or not paths[0].is_file():
        raise DevError("Moon did not report exactly one private native executable")
    return paths[0]


def compiler_error(
    report: bytes, staged: Path, project: Path, inputs: frozenset[str],
) -> str | None:
    """Report the first structured error against the original captured source."""
    for line in report.splitlines():
        try:
            item = json.loads(line)
        except ValueError:
            continue
        if not isinstance(item, dict) or item.get("$message_type") != "diagnostic":
            continue
        message = item.get("message")
        if item.get("level") != "error" or not isinstance(message, str):
            continue
        path = item.get("path")
        location = item.get("loc")
        where = ""
        if isinstance(path, str):
            candidate = Path(path)
            if candidate.is_absolute() and candidate.is_relative_to(staged):
                candidate = candidate.relative_to(staged)
            # Map only exact captured inputs, never resolve diagnostic paths.
            if candidate.as_posix() in inputs:
                where = str(project / candidate)
                if isinstance(location, str):
                    where += ":" + location
                where += ": "
        return where + message[:2048]
    return None


def build_environment() -> dict[str, str]:
    allowed = ("PATH", "MOON_HOME", "HOME", "LANG", "LC_ALL")
    environment = {name: os.environ[name] for name in allowed if name in os.environ}
    # Popen uses a private staging directory, but toolchain paths are supplied
    # relative to the developer's invoking directory.
    path = environment.get("PATH", os.defpath)
    environment["PATH"] = os.pathsep.join(
        os.path.abspath(entry or ".") for entry in path.split(os.pathsep)
    )
    if environment.get("MOON_HOME"):
        environment["MOON_HOME"] = os.path.abspath(environment["MOON_HOME"])
    return environment


def build(
    staged: Path, target: Path, module: str, control: Control, *,
    project: Path, inputs: frozenset[str], package: str = "cmd/main",
) -> Path:
    environment = build_environment()
    moon = shutil.which("moon", path=environment["PATH"])
    if moon is None:
        raise DevError("Moon CLI not found on PATH; check moon --version")
    command = [
        moon, "build", package, "--target", "native", "--frozen", "--deny-warn",
        "--output-json", "--diagnostic-limit", "12", "--target-dir", str(target),
    ]
    temporary = target.parent / "temp"
    temporary.mkdir()
    environment["TMPDIR"] = str(temporary)
    with tempfile.TemporaryFile(dir=temporary) as output, tempfile.TemporaryFile(dir=temporary) as diagnostics:
        control.check()
        proc = subprocess.Popen(
            command, cwd=staged, env=environment, stdout=output, stderr=diagnostics,
            stdin=subprocess.DEVNULL, start_new_session=True,
        )
        try:
            deadline = time.monotonic() + 45
            while proc.poll() is None:
                control.check()
                if time.monotonic() >= deadline:
                    raise DevError("Moon build exceeded 45 seconds")
                time.sleep(0.05)
            control.check()
            output.seek(0)
            report = output.read(64 * 1024 + 1)
            if proc.returncode:
                detail = compiler_error(report, staged, project, inputs)
                if detail is None:
                    diagnostics.seek(0)
                    detail = diagnostics.read(16 * 1024).decode("utf-8", errors="replace").strip()
                raise DevError(detail or f"Moon build exited {proc.returncode}")
            if len(report) > 64 * 1024:
                raise DevError("Moon exceeded the 64 KiB executable report limit")
            return build_executable(report, target, module, package=package)
        finally:
            stop_child(proc)


def endpoint(port: int) -> str:
    loopback = int.from_bytes(socket.inet_aton("127.0.0.1"), sys.byteorder)
    return f"{loopback:08X}:{port:04X}"


def owns_socket(pid: int, port: int, state: str, peer: int | None = None) -> bool:
    """Match only a socket inode held open by the owned service process."""
    process = Path("/proc") / str(pid)
    inodes = set()
    try:
        for fd in (process / "fd").iterdir():
            try:
                path = os.readlink(fd)
            except FileNotFoundError:
                continue
            if path.startswith("socket:[") and path.endswith("]"):
                inodes.add(path[8:-1])
        with (process / "net" / "tcp").open(encoding="ascii") as sockets:
            next(sockets, None)
            for line in sockets:
                row = line.split()
                if (len(row) > 9 and row[1] == endpoint(port) and row[3] == state
                        and row[9] in inodes and (peer is None or row[2] == endpoint(peer))):
                    return True
    except FileNotFoundError:
        return False
    return False


def check_port(port: int) -> None:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            probe.bind(("127.0.0.1", port))
        except OSError as error:
            raise DevError(f"cannot bind 127.0.0.1:{port}: {error.strerror}") from error


def await_listener(child: subprocess.Popen, port: int, control: Control, *, label: str = "Tasks") -> None:
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        control.check()
        if child.poll() is not None:
            raise DevError(f"{label} process exited before listening (status {child.returncode})")
        if owns_socket(child.pid, port, "0A"):
            return
        time.sleep(0.05)
    raise DevError(f"{label} did not own the requested IPv4 loopback listener within 5 seconds")
