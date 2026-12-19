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
        self.send_response_only(200)
        self.send_header("Content-Type", "Text/Event-Stream; charset=utf-8")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        if self.path == "/stop?topic=books":
            assert self.headers["Last-Event-ID"] == "saved"
            self.send_chunk(b"id: first\ndata: ready\n\n")
            # No final chunk or peer EOF. Client must deliver and stop itself.
            self.connection.settimeout(4)
            assert self.connection.recv(1) == b""
            self.server.seen.append("stopped before EOF")
        elif self.path == "/finite":
            assert "Last-Event-ID" not in self.headers
            self.send_chunk(b"data: done\n\n")
            self.send_chunk(b"id: next\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.server.seen.append("finite")
        elif self.path == "/resume":
            assert self.headers["Last-Event-ID"] == "next"
            self.send_chunk(b"id: shelf \ndata: resumed\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.server.seen.append("resumed from observed cursor")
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
            for _ in range(4):
                peer.handle_request()

        future = workers.submit(serve)
        env = {**os.environ, "SHANHAI_SSE_TEST_ORIGIN": f"http://127.0.0.1:{peer.server_port}"}
        subprocess.run(
            ["moon", "test", "--package", "shanhai/shanhai/client", "--target", "native", "--frozen",
             "--deny-warn", "--file", "sse_once_live_wbtest.mbt"],
            cwd=root,
            env=env,
            check=True,
            timeout=20,
        )
        example = subprocess.run(
            ["moon", "run", "examples/sse_client", "--target", "native", "--frozen",
             "--", str(peer.server_port)],
            cwd=root,
            check=True,
            text=True,
            capture_output=True,
            timeout=20,
        )
        assert example.stdout == "done\ncursor: next\n", example.stdout
        future.result(timeout=25)
        assert peer.seen == ["stopped before EOF", "finite", "resumed from observed cursor", "finite"], peer.seen
    print("SSE one-shot: early delivery, finite resume, and refusal of a lossy cursor verified")


if __name__ == "__main__":
    main()
