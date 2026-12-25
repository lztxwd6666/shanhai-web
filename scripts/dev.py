"""Build and restart one trusted generated service in the Linux foreground."""

import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import re
import secrets
import signal
import stat
import subprocess
import sys
import tempfile
import time

from check_tasks import parse_members
import dev_profile
from dev_inputs import DIRECTORY_FLAGS, InputStamp, ScanError, snapshot
from dev_process import (
    Control, DevError, StopRequested, await_listener, build, check_port, stop_child,
)
from new import (
    ROOT, EXAMPLE, MINIMAL_TEST_IMPORTS, SHANHAI_MODULE, CheckoutMetadataError, checkout_metadata, is_release_version, tasks_manifest,
    tasks_workspace_manifest, tasks_workspace_members,
)

PACKAGE = "cmd/main"
DOMAIN = "domain"
DOMAIN_MANIFEST = b'supported_targets = "-all+native"\n'
WATCH_INTERVAL = 0.25
SOURCE_LIMIT = 2 * 1024 * 1024
REQUIRED = {
    "moon.mod", "moon.work", f"{PACKAGE}/moon.pkg", f"{PACKAGE}/main.mbt",
    f"{PACKAGE}/routes.mbt", f"{PACKAGE}/store.mbt",
}


def watched(project: Path, *, with_domain: bool = False, minimal: bool = False) -> tuple[InputStamp, ...]:
    if minimal:
        current = snapshot(project, entry_limit=512, depth_limit=0, descend_into=frozenset())
        required = {"moon.mod", "moon.work", "moon.pkg", "main.mbt"}
        picked = tuple(item for item in current if item.path in required or item.path.endswith(".mbt"))
        missing = required - {item.path for item in picked}
        if missing:
            raise DevError("missing generated minimal inputs: " + ", ".join(sorted(missing)))
        check_source_limit(picked, "minimal")
        return picked
    packages = {PACKAGE, DOMAIN} if with_domain else {PACKAGE}
    required = REQUIRED | {f"{DOMAIN}/moon.pkg"} if with_domain else REQUIRED
    current = snapshot(
        project, entry_limit=512, depth_limit=2, descend_into=frozenset({"cmd", *packages}),
    )
    picked = tuple(item for item in current if item.path in required or (
        Path(item.path).parent.as_posix() in packages and item.path.endswith(".mbt")
    ))
    missing = required - {item.path for item in picked}
    if missing:
        raise DevError("missing generated Tasks inputs: " + ", ".join(sorted(missing)))
    check_source_limit(picked, "Tasks")
    return picked


def check_source_limit(picked: tuple[InputStamp, ...], profile: str) -> None:
    if len(picked) > 64 or sum(item.size for item in picked) > SOURCE_LIMIT:
        raise DevError(f"{profile} development input limit is 64 files and 2 MiB")


def same_stamp(before: InputStamp, info: os.stat_result) -> bool:
    return stat.S_ISREG(info.st_mode) and (
        before.size, before.mtime_ns, before.ctime_ns, before.device, before.inode,
    ) == (
        info.st_size, info.st_mtime_ns, info.st_ctime_ns, info.st_dev, info.st_ino,
    )


def captured(directory: int, name: str, expected: InputStamp) -> bytes:
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    fd = os.open(name, flags, dir_fd=directory)
    try:
        if not same_stamp(expected, os.fstat(fd)):
            raise DevError(f"input changed during capture: {expected.path}")
        with os.fdopen(fd, "rb", closefd=False) as source:
            data = source.read(expected.size + 1)
        if len(data) != expected.size or not same_stamp(expected, os.fstat(fd)):
            raise DevError(f"input changed during capture: {expected.path}")
        return data
    finally:
        os.close(fd)


def generated_module(data: bytes, *, profile: str = "Tasks") -> str:
    declaration = re.match(rb'name = "local/([a-z][a-z0-9_-]*)"\n', data)
    dependency = re.search(
        rb'^  "' + re.escape(SHANHAI_MODULE.encode("ascii")) + rb'@([0-9A-Za-z.+-]+)",$',
        data, flags=re.MULTILINE,
    )
    if declaration is not None and dependency is not None:
        name = declaration[1].decode("ascii")
        recorded = dependency[1].decode("ascii")
        if is_release_version(recorded) and data == tasks_manifest(name, recorded).encode("utf-8"):
            return "local/" + name
    raise DevError(f"dev requires unchanged generated {profile} input: moon.mod")


def generated_package_variants(starter: bytes) -> tuple[bytes, ...]:
    # Only these two reviewed first-party lines may be inserted, in order.
    # Keep every other starter byte fixed; never parse arbitrary configuration.
    server = b'  "lztxwd6666/shanhai-web/server",\n'
    validation = b'  "lztxwd6666/shanhai-web/validation",\n'
    anchor = server + validation
    if starter.count(anchor) != 1:
        return (starter,)
    sse = b'  "lztxwd6666/shanhai-web/sse",\n'
    template = b'  "lztxwd6666/shanhai-web/template",\n'
    return (starter,) + tuple(
        starter.replace(anchor, server + extra + validation, 1)
        for extra in (sse, template, sse + template)
    )


def stage_sources(
    project: Path, destination: Path, inputs: tuple[InputStamp, ...], *, with_domain: bool = False,
) -> str:
    version = checkout_metadata(ROOT)["version"]
    strict = {
        f"{PACKAGE}/main.mbt": (
            (EXAMPLE / "main.mbt").read_bytes(),
            (EXAMPLE / "main_before_listener_profile.mbt.in").read_bytes(),
            (EXAMPLE / "main_before_tcp_preflight.mbt.in").read_bytes(),
            (EXAMPLE / "main_before_existing_db.mbt.in").read_bytes(),
        ),
        f"{PACKAGE}/moon.pkg": generated_package_variants((EXAMPLE / "moon.pkg").read_bytes()),
    }
    (destination / PACKAGE).mkdir(parents=True)
    with ExitStack() as stack:
        root = os.open(project, DIRECTORY_FLAGS)
        stack.callback(os.close, root)
        cmd = os.open("cmd", DIRECTORY_FLAGS, dir_fd=root)
        stack.callback(os.close, cmd)
        package = os.open("main", DIRECTORY_FLAGS, dir_fd=cmd)
        stack.callback(os.close, package)
        module_stamp = next((entry for entry in inputs if entry.path == "moon.mod"), None)
        if module_stamp is None:
            raise DevError("missing generated Tasks inputs: moon.mod")
        module_data = captured(root, "moon.mod", module_stamp)
        module = generated_module(module_data)
        directories = {PACKAGE: package, ".": root}
        if with_domain:
            domain = os.open(DOMAIN, DIRECTORY_FLAGS, dir_fd=root)
            stack.callback(os.close, domain)
            directories[DOMAIN] = domain
            (destination / DOMAIN).mkdir()
            strict[f"{DOMAIN}/moon.pkg"] = (DOMAIN_MANIFEST,)
            line = f'  "{module}/domain",\n'.encode("ascii")
            strict[f"{PACKAGE}/moon.pkg"] = tuple(
                variant.replace(b'import {\n', b'import {\n' + line, 1)
                for variant in strict[f"{PACKAGE}/moon.pkg"]
            )
        for entry in inputs:
            path = Path(entry.path)
            name = path.name
            data = module_data if entry.path == "moon.mod" else captured(
                directories[path.parent.as_posix()], name, entry,
            )
            if entry.path == "moon.mod":
                # The pinned local workspace member supplies the current
                # checkout; only its private staged dependency is updated.
                data = tasks_manifest(module.removeprefix("local/"), version).encode("utf-8")
            if entry.path in strict and data not in strict[entry.path]:
                raise DevError(f"dev requires unchanged generated Tasks input: {entry.path}")
            if entry.path == "moon.work":
                try:
                    members = parse_members(data)
                except ScanError as error:
                    raise DevError(f"dev requires generated moon.work members: {error}") from error
                if members != tasks_workspace_members(project):
                    raise DevError("dev requires unchanged generated Tasks input: moon.work members")
                data = tasks_workspace_manifest(destination).encode("utf-8")
            (destination / entry.path).write_bytes(data)
    return module


def stage_minimal(project: Path, destination: Path, inputs: tuple[InputStamp, ...]) -> str:
    version = checkout_metadata(ROOT)["version"]
    expected_package = (ROOT / "scripts/scaffold/moon.pkg.template").read_bytes()
    server = b'  "lztxwd6666/shanhai-web/server",\n'
    middleware = b'  "lztxwd6666/shanhai-web/middleware",\n'
    runtime_variants = (expected_package, expected_package.replace(server, middleware + server, 1))
    destination.mkdir()
    with ExitStack() as stack:
        root = os.open(project, DIRECTORY_FLAGS)
        stack.callback(os.close, root)
        items = {entry.path: entry for entry in inputs}
        module = generated_module(captured(root, "moon.mod", items["moon.mod"]), profile="minimal")
        for name, stamp in items.items():
            if name == "moon.mod":
                data = tasks_manifest(module.removeprefix("local/"), version).encode("utf-8")
            else:
                data = captured(root, name, stamp)
            if name == "moon.pkg":
                data = data.removesuffix(MINIMAL_TEST_IMPORTS.encode("ascii"))
                if data not in runtime_variants:
                    raise DevError("dev requires unchanged generated minimal input: moon.pkg")
            if name == "moon.work":
                try:
                    members = parse_members(data)
                except ScanError as error:
                    raise DevError(f"dev requires generated moon.work members: {error}") from error
                if members != tasks_workspace_members(project):
                    raise DevError("dev requires unchanged generated minimal input: moon.work members")
                data = tasks_workspace_manifest(destination).encode("utf-8")
            (destination / name).write_bytes(data)
    return module



def log(message: str) -> None:
    print(f"dev: {message}", file=sys.stderr, flush=True)


class BuildSuperseded(DevError):
    """The captured source or listener limits no longer match the project."""


class Foreground:
    def __init__(self, project: Path, scratch: Path, port: int, control: Control, *,
                 with_domain: bool = False, minimal: bool = False, limits: dict[str, int] | None = None,
                 port_from_profile: bool = False):
        self.project = project
        self.scratch = scratch
        self.port = port
        self.control = control
        self.with_domain = with_domain
        self.minimal = minimal
        self.child = None
        self.started_once = False
        self.port_from_profile = port_from_profile
        self.limits = dict(limits or {})
        self.built_inputs = None
        self.program = scratch / "dev-worker"
        self.settings = {
            "SHANHAI_HOST": "127.0.0.1",
            "SHANHAI_PORT": str(port),
            "SHANHAI_SHUTDOWN_TIMEOUT_MS": "1500",
        }
        if minimal:
            return
        secret = secrets.token_hex(32)
        token = scratch / "token"
        fd = os.open(token, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="ascii") as file:
            file.write(secret + "\n")
        self.settings.update(TASKS_DB=str(scratch / "tasks.sqlite3"), TASKS_TOKEN=secret)
        log(f"disposable development token file: {token}")

    def close(self) -> None:
        if self.child is not None:
            stop_child(self.child)
            self.child = None

    def waiting_state(self) -> str:
        if self.child is not None:
            return "keeping last good server"
        return "waiting for the next saved revision"

    def snapshot_inputs(self) -> tuple[InputStamp, ...]:
        if self.minimal:
            return watched(self.project, minimal=True)
        return watched(self.project, with_domain=self.with_domain)

    def read_limits(self) -> dict[str, int]:
        values = dev_profile.settings(self.project)
        file_port = values.pop("port", None)
        if self.port_from_profile and file_port != self.port:
            raise DevError(f"{dev_profile.NAME}: restart dev to change or remove the project port")
        return values

    def compile(self, area: Path, inputs: tuple[InputStamp, ...]) -> Path:
        staged = area / "project"
        if self.minimal:
            module = stage_minimal(self.project, staged, inputs)
        else:
            module = stage_sources(self.project, staged, inputs, with_domain=self.with_domain)
        return build(staged, area / "target", module, self.control,
                     project=self.project, inputs=frozenset(entry.path for entry in inputs),
                     package="." if self.minimal else PACKAGE)

    def replace_worker(self, limits: dict[str, int]) -> None:
        environment = self.settings.copy()
        for key, value in limits.items():
            if key in dev_profile.LIMITS:
                environment["SHANHAI_" + key.upper()] = str(value)
        self.control.check()
        self.close()
        self.control.check()
        try:
            self.child = subprocess.Popen(
                [str(self.program)], cwd=self.scratch, env=environment,
                stdin=subprocess.DEVNULL, start_new_session=True,
            )
            if self.minimal:
                await_listener(self.child, self.port, self.control, label="minimal service")
            else:
                await_listener(self.child, self.port, self.control)
        except (DevError, OSError) as error:
            candidate = f"pid {self.child.pid}: " if self.child is not None else ""
            self.close()
            if not self.started_once:
                raise
            log(f"replacement startup failed; {self.waiting_state()}: {candidate}{error}")
            return
        self.started_once = True
        self.limits = limits
        log(f"listening on http://127.0.0.1:{self.port} (pid {self.child.pid})")

    def confirm_revision(self, inputs: tuple[InputStamp, ...], limits: dict[str, int]) -> None:
        try:
            current = self.snapshot_inputs(), self.read_limits()
        except (DevError, OSError, ScanError) as error:
            if self.started_once:
                raise BuildSuperseded(str(error)) from error
            raise
        if current != (inputs, limits):
            raise BuildSuperseded("inputs changed during build")

    def rebuild(self, inputs: tuple[InputStamp, ...], *, limits: dict[str, int] | None = None) -> None:
        limits = self.limits if limits is None else limits
        with tempfile.TemporaryDirectory(prefix="build-", dir=self.scratch) as private:
            try:
                executable = None if inputs == self.built_inputs else self.compile(Path(private), inputs)
                self.confirm_revision(inputs, limits)
                if executable is not None:
                    os.replace(executable, self.program)
                    self.built_inputs = inputs
            except BuildSuperseded:
                raise
            except (CheckoutMetadataError, DevError, OSError, ScanError) as error:
                if not self.started_once:
                    raise
                log(f"build failed; {self.waiting_state()}: {error}")
                return
            self.replace_worker(limits)

    def start(self) -> tuple[InputStamp, ...]:
        inputs = self.snapshot_inputs()
        try:
            self.rebuild(inputs)
        except BuildSuperseded:
            self.control.check()
            log("initial build superseded by an edit; checking for a stable revision")
            inputs, limits = self.snapshot_inputs(), self.read_limits()
            time.sleep(WATCH_INTERVAL)
            self.control.check()
            if (self.snapshot_inputs(), self.read_limits()) != (inputs, limits):
                raise DevError("inputs still changing during startup; try again after saving")
            self.rebuild(inputs, limits=limits)
        return inputs

    def run(self) -> None:
        attempted = steady = (self.start(), self.limits)
        scan_failure = None
        while True:
            self.control.check()
            if self.child is not None and self.child.poll() is not None:
                status = self.child.returncode
                self.child = None
                # A ready worker has exited. Preserve the session's scratch
                # database and token; only a new stable revision restarts.
                label = "minimal service" if self.minimal else "Tasks"
                log(f"{label} process exited (status {status}); {self.waiting_state()}")
            time.sleep(WATCH_INTERVAL)
            self.control.check()
            try:
                observed = (self.snapshot_inputs(), self.read_limits())
            except (OSError, ScanError, DevError) as error:
                if str(error) != scan_failure:
                    scan_failure = str(error)
                    log(f"input scan failed; {self.waiting_state()}: {error}")
                steady = None
                continue
            scan_failure = None
            if observed == steady and observed != attempted:
                try:
                    self.rebuild(observed[0], limits=observed[1])
                except BuildSuperseded as error:
                    log(f"build discarded; {self.waiting_state()}: {error}")
                    # A discarded candidate never replaced the running worker.
                    # Do not suppress that revision when a partial save is repaired.
                    attempted = (self.built_inputs, self.limits) if self.child is not None else None
                    steady = None
                    continue
                attempted = observed
            steady = observed


def regular_at(directory: int, name: str) -> bool:
    try:
        return stat.S_ISREG(os.stat(name, dir_fd=directory, follow_symlinks=False).st_mode)
    except FileNotFoundError:
        return False


def infer_starter(project: Path) -> str:
    """Keep Tasks as the fallback; identify only an intact root minimal layout."""
    with ExitStack() as stack:
        root = os.open(project, DIRECTORY_FLAGS)
        stack.callback(os.close, root)
        if not all(regular_at(root, name) for name in ("moon.mod", "moon.work", "moon.pkg", "main.mbt")):
            return "tasks"
        # A Tasks entry marker keeps precedence, even when a partial save
        # leaves only one of its two files and the app has a root package.
        # Never follow a symlink while probing the layout.
        try:
            cmd = os.open("cmd", DIRECTORY_FLAGS, dir_fd=root)
            stack.callback(os.close, cmd)
            entry = os.open("main", DIRECTORY_FLAGS, dir_fd=cmd)
            stack.callback(os.close, entry)
        except (FileNotFoundError, NotADirectoryError):
            return "minimal"
        if regular_at(entry, "moon.pkg") or regular_at(entry, "main.mbt"):
            return "tasks"
        return "minimal"


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "project", type=Path, help="trusted generated project (use . from its root)",
    )
    parser.add_argument("--port", type=int, help="IPv4 loopback port (overrides project shanhai.dev.json)")
    parser.add_argument("--starter", choices=("tasks", "minimal"),
                        help="generated starter profile (default: infer minimal layout, otherwise Tasks)")
    parser.add_argument("--with-domain", action="store_true", help="watch the fixed app-owned domain package")


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    if args.port is not None and not 1024 <= args.port <= 65535:
        parser.error("--port must be in 1024..65535")
    if args.starter == "minimal" and args.with_domain:
        parser.error("--with-domain requires the Tasks starter")
    label = "minimal" if args.starter == "minimal" else "Tasks"
    control = Control()
    signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
    original = {signum: signal.signal(signum, control.signal) for signum in signals}
    try:
        project = Path.cwd() if args.project == Path(".") else args.project
        if project.is_symlink() or not re.fullmatch(r"[a-z][a-z0-9_-]*", project.name):
            raise DevError(f"choose an ordinary generated {label} project directory")
        project = project.parent.resolve(strict=True) / project.name
        if project == ROOT or ROOT in project.parents:
            raise DevError(f"choose a generated {label} project outside the checkout")
        minimal = (args.starter or infer_starter(project)) == "minimal"
        if minimal and args.with_domain:
            parser.error("--with-domain requires the Tasks starter")
        limits = dev_profile.settings(project)
        profile_port = limits.pop("port", None)
        port = args.port if args.port is not None else profile_port
        if port is None:
            parser.error("provide --port or set port in project shanhai.dev.json")
        check_port(port)
        with tempfile.TemporaryDirectory(prefix="shanhai-dev-") as private:
            worker = Foreground(project, Path(private), port, control, with_domain=args.with_domain,
                                minimal=minimal, limits=limits, port_from_profile=args.port is None)
            try:
                worker.run()
            finally:
                worker.close()
    except StopRequested:
        return 0
    except (CheckoutMetadataError, OSError, ScanError, DevError, subprocess.TimeoutExpired) as error:
        parser.exit(1, f"dev: {error}\n")
    finally:
        for signum, handler in original.items():
            signal.signal(signum, handler)
    return 0
