#!/usr/bin/env python3
"""Verify a normal one-shot SSE consumer with a separate loopback peer."""

from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import os
import subprocess


class Peer(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        self.close_connection = True
        assert self.headers["Host"] == f"127.0.0.1:{self.server.server_port}"
        assert self.headers["Accept"] == "text/event-stream"
        assert self.headers["Accept-Encoding"] == "identity"
        assert self.headers["Connection"] == "close"
        assert "Cookie" not in self.headers
        if self.path == "/hinted":
            assert "Last-Event-ID" not in self.headers
            event = b"event: update\nid: hint-next\ndata: ready after hints\n\n"
            self.wfile.write(
                b"HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload\r\n\r\n"
                b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
                b"Transfer-Encoding: chunked\r\n\r\n"
                + f"{len(event):x}\r\n".encode("ascii") + event + b"\r\n0\r\n\r\n"
            )
            self.connection.settimeout(4)
            assert self.connection.recv(1) == b""
            self.server.seen.append("early hints followed by one finite event")
            return
        if self.path == "/fixed-batch":
            assert self.headers.get_all("Last-Event-ID") == ["saved"]
            body = b"data: inherited batch\n\nid: fixed-next\ndata: finite batch\n\nid: unfinished\n"
            self.send_response_only(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body[:20])
            self.wfile.write(body[20:])
            self.connection.settimeout(4)
            assert self.connection.recv(1) == b""
            self.server.seen.append("fixed-length batch, client closed first")
            return
        self.send_response_only(200)
        self.send_header("Content-Type", "Text/Event-Stream; charset=utf-8")
        self.send_header("Transfer-Encoding", "chunked")
        if self.path == "/finite" and "Last-Event-ID" not in self.headers:
            self.send_header("Trailer", "X-Batch")
        self.end_headers()
        if self.path == "/stop?topic=books":
            assert self.headers["Last-Event-ID"] == "saved"
            self.send_chunk(b"id: first\ndata: ready\n\n")
            # No final chunk or peer EOF. Client must deliver and stop itself.
            self.connection.settimeout(4)
            assert self.connection.recv(1) == b""
            self.server.seen.append("stopped before EOF")
        elif self.path == "/idle":
            assert "Last-Event-ID" not in self.headers
            self.send_chunk(b"id: idle-next\ndata: subscription ready\n\n")
            # A normal quiet subscription stays open after its initial event.
            self.connection.settimeout(4)
            assert self.connection.recv(1) == b""
            self.server.seen.append("deadline closed the open stream")
        elif self.path == "/heartbeat":
            assert "Last-Event-ID" not in self.headers
            self.send_chunk(b": connected\n\n")
            self.send_chunk(b"id: shelf-7\ndata: green\n")
            self.send_chunk(b": heartbeat\n")
            self.send_chunk(b"data: tea\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.connection.settimeout(4)
            assert self.connection.recv(1) == b""
            self.server.seen.append("multiline event with comments, client closed")
        elif self.path == "/finite" and "Last-Event-ID" in self.headers:
            assert self.headers.get_all("Last-Event-ID") == ["next"]
            self.send_chunk(b"id: after-next\ndata: resumed example\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.server.seen.append("example resumed on the same URL")
        elif self.path == "/finite":
            assert "Last-Event-ID" not in self.headers
            self.send_chunk(b"data: done\n\n")
            self.send_chunk(b"id: next\n\n")
            # HTTP ends cleanly, but the next SSE block never gets its blank line.
            self.send_chunk(b"id: future\n")
            self.send_chunk(b"data: queued\n")
            self.wfile.write(b"0\r\nX-Batch: books\r\n\r\n")
            # The completed chunk framing, not socket EOF, must end the call.
            # Keep our side open and check that the client sends FIN first.
            self.connection.settimeout(4)
            assert self.connection.recv(1) == b""
            self.server.seen.append("unfinished event at terminal trailers, client closed first")
        elif self.path == "/resume":
            assert self.headers["Last-Event-ID"] == "next"
            self.send_chunk(b"id: shelf \ndata: resumed\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.server.seen.append("resumed from observed cursor")
        elif self.path == "/unicode":
            assert "Last-Event-ID" not in self.headers
            cursor = "書架-é".encode("utf-8")
            # Split the BOM, a UTF-8 code point, and the blank CRLF line
            # across transfer chunks, not just across socket writes.
            self.send_chunk(b"\xef")
            self.send_chunk(b"\xbb\xbfid: " + cursor[:2])
            self.send_chunk(cursor[2:] + b"\r")
            self.send_chunk(b"\ndata: first batch\r\n\r")
            self.send_chunk(b"\n")
            self.wfile.write(b"0\r\n\r\n")
            self.server.seen.append("unicode cursor emitted")
        elif self.path == "/unchanged":
            wire = self.headers["Last-Event-ID"].encode("latin-1")
            assert wire == "書架-é".encode("utf-8"), wire
            self.send_chunk(b"data: inherited without update\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.server.seen.append("unicode cursor inherited without update")
        elif self.path == "/reset":
            # Python's HTTP parser exposes header octets as ISO-8859-1 text.
            wire = self.headers["Last-Event-ID"].encode("latin-1")
            assert wire == "書架-é".encode("utf-8"), wire
            self.send_chunk(b"data: after resume\n\n")
            self.send_chunk(b"id:\ndata: cleared\n\n")
            self.send_chunk(b"data: after clear\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.server.seen.append("unicode cursor echoed, then reset")
        elif self.path == "/no-cursor":
            assert "Last-Event-ID" not in self.headers
            self.send_chunk(b"data: after reset\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.server.seen.append("reset omits header")
        else:
            raise AssertionError(self.path)

    def send_chunk(self, data):
        self.wfile.write(f"{len(data):x}\r\n".encode() + data + b"\r\n")


def main():
    root = Path(__file__).resolve().parents[2]
    with HTTPServer(("127.0.0.1", 0), Peer) as peer, ThreadPoolExecutor(1) as workers:
        peer.seen = []
        peer.timeout = 10

        def serve():
            for _ in range(13):
                peer.handle_request()

        future = workers.submit(serve)
        env = {**os.environ, "SHANHAI_SSE_TEST_ORIGIN": f"http://127.0.0.1:{peer.server_port}"}
        subprocess.run(
            ["moon", "test", "--package", "lztxwd6666/shanhai-web/client", "--target", "native", "--frozen",
             "--deny-warn", "--file", "sse_once_live_wbtest.mbt"],
            cwd=root,
            env=env,
            check=True,
            timeout=20,
        )
        example = [
            "moon", "run", "examples/sse_client", "--target", "native", "--frozen",
            "--", str(peer.server_port),
        ]
        first = subprocess.check_output(example, cwd=root, text=True, timeout=20)
        assert first == "done\ncursor: next\n", first
        cursor = first.splitlines()[-1].removeprefix("cursor: ")
        resumed = subprocess.check_output([*example, cursor], cwd=root, text=True, timeout=20)
        assert resumed == "resumed example\ncursor: after-next\n", resumed
        future.result(timeout=25)
        # Tests can interleave; each uses distinct loopback routes.
        unicode_sequence = [
            "unicode cursor emitted", "unicode cursor inherited without update",
            "unicode cursor echoed, then reset",
            "reset omits header",
        ]
        assert [step for step in peer.seen if step in unicode_sequence] == unicode_sequence, peer.seen
        hinted = "early hints followed by one finite event"
        assert peer.seen.count(hinted) == 1, peer.seen
        idle = "deadline closed the open stream"
        assert peer.seen.count(idle) == 1, peer.seen
        heartbeat = "multiline event with comments, client closed"
        assert peer.seen.count(heartbeat) == 1, peer.seen
        fixed = "fixed-length batch, client closed first"
        assert peer.seen.count(fixed) == 1, peer.seen
        assert [step for step in peer.seen if step not in (*unicode_sequence, hinted, idle, heartbeat, fixed)] == [
            "stopped before EOF", "unfinished event at terminal trailers, client closed first",
            "resumed from observed cursor", "unfinished event at terminal trailers, client closed first",
            "example resumed on the same URL",
        ], peer.seen
    print("SSE one-shot: early delivery, deadline after delivery, 103 then final event, multiline event with comments, fixed-length and trailer completion before peer EOF without advancing an unfinished cursor, split BOM/CRLF with UTF-8 resume and cursor inheritance, reset, lossy cursor refusal, and same-URL CLI resume verified")


if __name__ == "__main__":
    main()
