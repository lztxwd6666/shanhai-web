"""Check two ordinary note edits over owned HTTP/1.1 and read back SQLite."""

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


def request(peer, method, command=None):
    _, child, port = peer
    assert owns_socket(child, port, "0A")
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        client.connect()
        peer_port = client.sock.getsockname()[1]
        deadline = time.monotonic() + 1
        while not owns_socket(child, port, "01", peer=peer_port):
            if time.monotonic() >= deadline:
                raise RuntimeError("owned note worker did not accept its connection")
            time.sleep(0.025)
        headers = {"Connection": "close"}
        body = None
        if command is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(command).encode("utf-8")
        client.request(method, "/notes/1", body=body, headers=headers)
        with client.getresponse() as reply:
            assert reply.version == 11 and reply.status == 200
            assert reply.getheader("Content-Type") == "application/json"
            data = reply.read(1025)
            assert len(data) <= 1024
            return json.loads(data), reply.getheader("ETag")
    finally:
        client.close()


def main(binary):
    with tempfile.TemporaryDirectory(prefix="shanhai-revision-note-") as directory:
        root = Path(directory)
        database = root / "notes.sqlite3"
        environment = {
            "PATH": os.defpath, "SHANHAI_HOST": "127.0.0.1",
            "SHANHAI_SHUTDOWN_TIMEOUT_MS": "1500", "REVISION_NOTE_DB": str(database),
        }
        with serving([str(binary.resolve(strict=True))], root, environment, root / "server.log") as peer:
            initial = {"id": 1, "title": "Draft", "revision": 1}
            assert request(peer, "GET") == (initial, '"note-1-r1"')
            for revision, title in ((1, "Café plan"), (2, "Review & publish")):
                row = {"id": 1, "title": title, "revision": revision + 1}
                expected = (row, f'"note-1-r{revision + 1}"')
                assert request(peer, "PUT", {"title": title, "revision": revision}) == expected
                assert request(peer, "GET") == expected
                with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
                    assert conn.execute("SELECT id,title,revision FROM notes").fetchall() == [
                        (1, title, revision + 1),
                    ]
    print("Two revision-bearing HTTP edits and independent SQLite readback verified")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    main(parser.parse_args().binary)
