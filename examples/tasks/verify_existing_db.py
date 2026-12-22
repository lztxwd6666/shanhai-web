"""Check a generated Tasks database with a packaged read-only preflight."""

from contextlib import closing
import os
from pathlib import Path
import socket
import sqlite3
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from verify_dev import ROOT, check_task, create_task, development_command, owned_request
from verify_strict_copy import TOKEN, build, serving, snapshot
from dev import stage_sources, watched


def main():
    with tempfile.TemporaryDirectory(prefix="shanhai-tasks-db-check-") as directory:
        root = Path(directory)
        project = root / "owned-tasks"
        development_command(project, ROOT)
        binary = build(project, root / "target")
        database = root / "tasks.sqlite3"
        with serving(binary, database) as peer:
            location, created = create_task(*peer, TOKEN)
            check_task(*peer, TOKEN, location, created)
            status, _, _, body = owned_request(*peer, "GET", "/readyz")
            assert (status, body) == (200, b"ready")
        closed = root / "closed.sqlite3"
        snapshot(database, closed)
        original = database.read_bytes()
        before = closed.read_bytes()
        # No credentials. An already-bound owned port prevents an accidental
        # server startup from being mistaken for successful read-only checking.
        with socket.socket() as reserved:
            reserved.bind(("127.0.0.1", 0))
            port = reserved.getsockname()[1]
            completed = subprocess.run(
                [str(binary), "--check-existing-db"], cwd=root,
                env={"PATH": os.defpath, "TASKS_DB": str(closed),
                     "SHANHAI_HOST": "127.0.0.1", "SHANHAI_PORT": str(port)},
                capture_output=True, timeout=5, check=True,
            )
        assert completed.stdout == b"tasks: existing database read check passed\n"
        assert completed.stderr == b""
        assert before == closed.read_bytes() and original == database.read_bytes()
        assert not any(Path(str(closed) + suffix).exists() for suffix in ("-wal", "-shm", "-journal"))
        with closing(sqlite3.connect(closed.as_uri() + "?mode=ro", uri=True)) as data:
            assert data.execute("SELECT id,title,done FROM tasks").fetchall() == [
                (int(created["id"]), created["title"], int(created["done"])),
            ]
        previous = Path(__file__).with_name("main_before_existing_db.mbt.in").read_bytes()
        (project / "cmd/main/main.mbt").write_bytes(previous)
        staged = root / "staged-previous"
        stage_sources(project, staged, watched(project))
        assert (staged / "cmd/main/main.mbt").read_bytes() == previous
        subprocess.run(
            ["moon", "check", "cmd/main", "--target", "native", "--frozen", "--deny-warn"],
            cwd=staged, check=True, timeout=45,
        )
    print("Packaged read-only preflight, snapshot bytes and previous dev entry verified")


if __name__ == "__main__":
    main()
