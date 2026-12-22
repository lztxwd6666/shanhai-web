"""Verify a generated Tasks project after upgrading its paired disposable checkout."""

import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile

from verify_dev import (
    ROOT, check_stopped, is_child, owned_get, source_helper, started, wait_log,
)


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-dev-upgrade-") as directory:
        root = Path(directory)
        checkout = root / "checkout"
        shutil.copytree(ROOT, checkout, ignore=shutil.ignore_patterns(".git", "_build", "_target"))
        project = root / "owned-tasks"
        temp = root / "scratch"
        temp.mkdir()
        cli = [sys.executable, "-B", str(checkout / "scripts/shanhai.py")]
        subprocess.run([*cli, "new", str(project)], cwd=root, check=True,
                       capture_output=True, timeout=5)
        manifest = project / "moon.mod"
        original = manifest.read_bytes()
        module = checkout / "moon.mod"
        before = module.read_text(encoding="utf-8")
        version = re.search(r'^version = "(\d+)\.(\d+)\.(\d+)([^"]*)"$', before, re.MULTILINE)
        if version is None:
            raise RuntimeError("expected a literal checkout release in disposable fixture")
        old = version[0]
        upgraded = f'version = "{version[1]}.{version[2]}.{int(version[3]) + 1}"'
        # This edits fixture metadata only, never the actual checkout or release.
        module.write_text(before.replace(old, upgraded, 1), encoding="utf-8")
        helper = source_helper(project)
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as reserve:
            reserve.bind(("127.0.0.1", 0))
            port = reserve.getsockname()[1]
        log = root / "foreground.log"
        with log.open("wb") as output:
            process = subprocess.Popen(
                [*cli, "dev", str(project), "--port", str(port)],
                cwd=root, env={**os.environ, "TMPDIR": str(temp)},
                stdout=output, stderr=output,
            )
            try:
                first = wait_log(process, log, started, 55)
                owned_get(process, first, port, b"ok")
                helper.write_text('fn live_text() -> String { "upgraded" }\n', encoding="utf-8")
                replacement = wait_log(process, log, lambda text: started(text, first), 55)
                owned_get(process, replacement, port, b"upgraded")
                assert not is_child(process, first)
                process.send_signal(signal.SIGINT)
                process.wait(timeout=8)
            finally:
                if process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                    process.wait(timeout=8)
        check_stopped(process, temp, port)
        assert manifest.read_bytes() == original
        print("Paired checkout version change: dev start/reload and unchanged project manifest verified")


if __name__ == "__main__":
    main()
