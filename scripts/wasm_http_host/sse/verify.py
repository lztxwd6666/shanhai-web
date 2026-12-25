"""Verify a socket-free linear-Wasm SSE consumer with an owned HTTP peer."""
from http.client import HTTPConnection
import json
from pathlib import Path
import subprocess
import tempfile
import time


HERE = Path(__file__).resolve().parent
CURSOR = "edition-書架-🍵"
EXPECTED = [
    {"events": [{"kind": "catalog", "data": "café\n茶", "id": CURSOR}],
     "update": CURSOR},
    {"events": [{"kind": "message", "data": "maps", "id": CURSOR}],
     "update": None},
    {"events": [], "update": ""},
    {"events": [{"kind": "message", "data": "fresh", "id": ""}],
     "update": None},
]


def build():
    result = subprocess.run(
        ["moon", "build", ".", "--target", "wasm", "--release", "--frozen",
         "--deny-warn", "--output-json", "-j", "1"],
        cwd=HERE, stdout=subprocess.PIPE, check=False, timeout=90,
    )
    if result.returncode:
        raise RuntimeError(result.stdout.decode(errors="replace"))
    records = (json.loads(line) for line in result.stdout.splitlines())
    artifact, = (
        item["path"] for item in records
        if item.get("$message_type") == "artifact"
        and item.get("target_backend") == "wasm"
        and item.get("package") == "local/wasm-sse-consumer"
    )
    return artifact


def record(pipe, body):
    pipe.write(len(body).to_bytes(2, "big") + body)
    pipe.flush()


def consume(artifact, port, cursor):
    headers = {"Accept": "text/event-stream", "Connection": "close"}
    if cursor is not None:
        headers["Last-Event-ID"] = cursor.encode("utf-8")
    conn = HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        conn.request("GET", "/events", headers=headers)
        response = conn.getresponse()
        assert response.status == 200
        assert response.headers.get_all("Content-Type") == ["text/event-stream"]
        lengths = response.headers.get_all("Content-Length")
        assert (
            lengths is not None and len(lengths) == 1
            and lengths[0].isascii() and lengths[0].isdigit()
        )
        size = int(lengths[0])
        # Leave room in the guest's byte budget to observe the EOF record.
        assert 0 < size < 256 and not response.headers.get_all("Transfer-Encoding")
        with subprocess.Popen(
            ["moonrun", "--policy", str(HERE / "no-net.json"), artifact],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            cwd=HERE,
        ) as guest:
            try:
                record(guest.stdin, (cursor or "").encode("utf-8"))
                consumed = chunks = 0
                # The first byte splits the leading BOM in the initial
                # response; later pieces may divide UTF-8 and CRLF.
                while piece := response.read(1 if consumed == 0 else 3):
                    consumed += len(piece)
                    chunks += 1
                    assert consumed <= size
                    record(guest.stdin, piece)
                # Do not tell the decoder EOF until HTTP framing completed.
                assert consumed == size and chunks > 1
                record(guest.stdin, b"")
                guest.stdin.close()
                guest.stdin = None
                stdout, stderr = guest.communicate(timeout=8)
                assert guest.returncode == 0 and not stderr, (stdout, stderr)
                return json.loads(stdout)
            finally:
                if guest.poll() is None:
                    guest.kill()
                    guest.wait(timeout=5)
    finally:
        conn.close()


def wait_for_port(path, peer):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if peer.poll() is not None:
            raise RuntimeError("Node peer exited before publishing its port")
        if path.exists():
            try:
                return json.loads(path.read_text())["port"]
            except json.JSONDecodeError:
                pass
        time.sleep(0.02)
    raise TimeoutError("Node peer did not publish its port")


def main():
    artifact = build()
    with tempfile.TemporaryDirectory(prefix="shanhai-wasm-sse-") as directory:
        ready = Path(directory) / "peer.json"
        with subprocess.Popen(
            ["node", str(HERE / "peer.mjs"), str(ready)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        ) as peer:
            try:
                port = wait_for_port(ready, peer)
                cursor = None
                for expected in EXPECTED:
                    # The host makes each new request explicitly. A missing
                    # update is not a reset; only a present empty ID clears it.
                    report = consume(artifact, port, cursor)
                    assert report == expected, report
                    if report["update"] is not None:
                        cursor = report["update"] or None
                assert cursor is None
                stdout, stderr = peer.communicate(timeout=8)
                assert peer.returncode == 0 and not stderr, (stdout, stderr)
                assert stdout == b"Node peer: four explicit GETs, exact UTF-8 resume and reset\n"
            finally:
                if peer.poll() is None:
                    peer.kill()
                    peer.wait(timeout=5)
    print("linear Wasm SSE guest: exact UTF-8 receipts, inherited cursor, silent reset; host owns four HTTP GETs")


if __name__ == "__main__":
    main()
