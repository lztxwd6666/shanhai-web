"""Prove an HTTP reservation does not block the loop while SQLite waits."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, contextmanager
import http.client
import os
from pathlib import Path
import selectors
import signal
import sqlite3
import subprocess
import tempfile
import time

from receipt_check import verify_read_during_write, verify_receipts


@contextmanager
def serving(executable, database):
    # Own this process group so a failed assertion also stops any worker.
    child = subprocess.Popen(
        [str(executable), str(database)], stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE, text=True, start_new_session=True,
    )
    try:
        with selectors.DefaultSelector() as sel:
            sel.register(child.stdout, selectors.EVENT_READ)
            assert sel.select(5), "server did not report its listener"
        address = child.stdout.readline().strip()
        assert address.startswith("127.0.0.1:") and child.poll() is None
        yield address, child.pid
    finally:
        try:
            os.killpg(child.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(child.pid, signal.SIGKILL)
            child.wait(timeout=5)
        child.stdout.close()


def worker_pids(parent):
    # Check only the new session this fixture owns. Filtering by session also
    # catches a reparented child, and works without CONFIG_PROC_CHILDREN.
    members = subprocess.run(
        ["ps", "-s", str(parent), "-o", "pid="], check=True, text=True,
        capture_output=True, timeout=2,
    )
    return {int(pid) for pid in members.stdout.split()} - {parent}


def peer(address, parent, database):
    host, port = address.rsplit(":", 1)
    assert host == "127.0.0.1"

    def request(method, path, timeout=4):
        with closing(http.client.HTTPConnection(host, int(port), timeout=timeout)) as client:
            client.request(method, path)
            response = client.getresponse()
            return response.status, response.read()

    assert request("GET", "/availability") == (200, b"available")
    with closing(sqlite3.connect(database, timeout=0)) as writer:
        writer.execute("BEGIN IMMEDIATE")
        # Until this independent writer releases its lock, no reservation
        # transaction can begin. An in-loop SQLite call would stall both GET
        # and overload rejection. Poll only the observable admission state.
        with ThreadPoolExecutor(max_workers=1) as pool:
            pending = pool.submit(request, "POST", "/reserve/1", 12)
            until = time.monotonic() + 3
            while request("GET", "/availability", timeout=2) == (200, b"available"):
                assert time.monotonic() < until, "reservation never occupied its slot"
                time.sleep(0.01)
            assert request("GET", "/availability") == (200, b"busy")
            # Admission precedes the async spawn. Confirm the worker itself
            # exists, not just the reserved slot. No other child is expected.
            running = worker_pids(parent)
            while not running:
                assert time.monotonic() < until, "admitted worker did not start"
                time.sleep(0.01)
                running = worker_pids(parent)
            assert len(running) == 1
            worker = running.pop()
            assert request("POST", "/reserve/2") == (503, b"busy")
            assert pending.result(timeout=10) == (504, b"outcome unknown")
        assert worker not in worker_pids(parent), "deadline returned before reaping"
        assert request("GET", "/availability") == (200, b"available")
        assert writer.execute("SELECT count(*) FROM receipts").fetchone() == (0,)
        writer.rollback()
    assert request("POST", "/reserve/2") == (200, b"reserved")
    assert request("POST", "/reserve/2") == (409, b"declined")
    assert request("POST", "/reserve/9999") == (400, b"invalid units")


def main():
    script = Path(__file__).resolve()
    with tempfile.TemporaryDirectory(prefix="shanhai-sqlite-isolation-") as temporary:
        root = Path(temporary)
        database = root / "stock.sqlite"
        with closing(sqlite3.connect(database)) as conn, conn:
            conn.executescript((script.parent / "schema.sql").read_text(encoding="utf-8"))
        subprocess.run(
            ["moon", "build", "examples/sqlite_isolated_write", "--target", "native",
             "--debug", "--frozen", "--deny-warn", "--target-dir", str(root / "build")],
            cwd=script.parents[2], check=True, timeout=90,
        )
        executable = root / "build/native/debug/build/examples/sqlite_isolated_write/sqlite_isolated_write.exe"
        with serving(executable, database) as (address, parent):
            peer(address, parent, database)
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
            assert conn.execute("SELECT id, units FROM stock").fetchall() == [(1, 1)]
            assert conn.execute("SELECT id, units FROM receipts").fetchall() == [(1, 2)]
        receipts = root / "reconciliation.sqlite"
        with closing(sqlite3.connect(receipts)) as conn, conn:
            conn.executescript((script.parent / "schema.sql").read_text(encoding="utf-8"))
        verify_receipts(executable, receipts, serving)
        overlap = root / "read-during-write.sqlite"
        with closing(sqlite3.connect(overlap)) as conn, conn:
            conn.executescript((script.parent / "schema.sql").read_text(encoding="utf-8"))
        verify_read_during_write(executable, overlap, serving)
    print("PASS committed read remains available while an independent write is admitted")
    print("PASS keyed receipt: unacknowledged write, restart readback, conflict and duplicate stock protection")
    print("PASS isolated SQLite reservation: responsive loop, admission, deadline, commit and rollback")


if __name__ == "__main__":
    main()
