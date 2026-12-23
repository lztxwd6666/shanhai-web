"""Check ordinary duplicate registration across restart on owned IPv4."""

import argparse
from contextlib import closing
import http.client
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tasks"))
from verify_packaged_launcher import serving
from dev_process import owns_socket


def submit(peer, command, status):
    _, child, port = peer
    assert owns_socket(child, port, "0A")
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        client.connect()
        local_port = client.sock.getsockname()[1]
        deadline = time.monotonic() + 1
        while not owns_socket(child, port, "01", peer=local_port):
            if time.monotonic() >= deadline:
                raise RuntimeError("owned registration worker did not accept the connection")
            time.sleep(0.025)
        client.request(
            "POST", "/registrations", json.dumps(command).encode("utf-8"),
            headers={"Connection": "close", "Content-Type": "application/json"},
        )
        with client.getresponse() as reply:
            assert reply.version == 11 and reply.status == status
            assert reply.getheader("Content-Type") == "application/json"
            data = reply.read(1025)
            assert len(data) <= 1024
            return data
    finally:
        client.close()


def read_rows(database):
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
        return conn.execute("SELECT id, request_id, title FROM registrations ORDER BY id").fetchall()


def main(binary):
    with tempfile.TemporaryDirectory(prefix="shanhai-registration-receipt-") as directory:
        root = Path(directory)
        database = root / "registrations.sqlite3"
        environment = {"PATH": os.defpath, "SHANHAI_HOST": "127.0.0.1",
                       "SHANHAI_SHUTDOWN_TIMEOUT_MS": "1500", "REGISTRATION_DB": str(database)}
        executable = [str(binary.resolve(strict=True))]
        command = {"request_id": "conference-042", "title": "Café Architecture"}
        with serving(executable, root, environment, root / "first.log") as peer:
            first = submit(peer, command, 201)
            assert json.loads(first) == {"id": "1", **command}
            assert submit(peer, command, 200) == first
        expected = [(1, command["request_id"], command["title"])]
        assert read_rows(database) == expected
        before = database.read_bytes()
        with serving(executable, root, environment, root / "restart.log") as peer:
            assert submit(peer, command, 200) == first
        assert read_rows(database) == expected and database.read_bytes() == before
    print("Registration returned one identical persisted receipt before and after restart")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    main(parser.parse_args().binary)
