#!/usr/bin/env python3
"""Verify normal direct HTTPS SSE exchanges against an owned Python TLS peer."""

from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, HTTPServer
import os
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/load"))
from client_default_loopback import make_fixtures


class Peer(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send_chunk(self, body):
        self.wfile.write(f"{len(body):x}\r\n".encode() + body + b"\r\n")

    def observe_close(self):
        # The bounded client must close first, without requiring peer TLS EOF.
        self.connection.settimeout(4)
        try:
            tail = self.connection.recv(1)
        except ssl.SSLEOFError:
            tail = b""
        assert tail == b"", tail

    def do_GET(self):
        self.close_connection = True
        assert self.connection.selected_alpn_protocol() == "http/1.1"
        assert self.headers["Host"] == f"localhost:{self.server.server_port}"
        assert self.headers["Accept"] == "text/event-stream"
        assert self.headers["Accept-Encoding"] == "identity"
        assert self.headers["Connection"] == "close"
        assert "Cookie" not in self.headers
        if self.path == "/batch-terminal" and "Last-Event-ID" in self.headers:
            assert self.headers.get_all("Last-Event-ID") == ["terminal-1"]
            assert self.server.seen.count("batch terminal checkpoint") == 1
            assert "batch terminal 204" not in self.server.seen
            self.send_response_only(204)
            self.end_headers()
            self.observe_close()
            self.server.seen.append("batch terminal 204")
            return
        self.send_response_only(200)
        self.send_header("Content-Type", "text/event-stream")
        if self.path == "/stop":
            assert "Last-Event-ID" not in self.headers
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.send_chunk(b"id: first\ndata: ready while open\n\n")
            # The response remains open, with no final chunk.
            self.observe_close()
            self.server.seen.append("stopped before TLS/HTTP EOF")
        elif self.path == "/finite" and "Last-Event-ID" not in self.headers:
            body = b"id: next\ndata: finite TLS batch\n\n"
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.observe_close()
            self.server.seen.append("fixed length completed before peer EOF")
        elif self.path == "/finite":
            assert self.headers.get_all("Last-Event-ID") == ["next"]
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.send_chunk(b"data: inherited\n\n")
            self.send_chunk(b"id: after-next\ndata: resumed TLS batch\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.observe_close()
            self.server.seen.append("resumed chunked body completed before peer EOF")
        elif self.path == "/batch-terminal":
            assert "batch terminal checkpoint" not in self.server.seen
            body = b"id: terminal-1\ndata: last batch\n\n"
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.observe_close()
            self.server.seen.append("batch terminal checkpoint")
        elif self.path == "/batch-series":
            cursor = self.headers.get("Last-Event-ID")
            assert cursor in (None, "checkpoint-1"), cursor
            body = (b"id: checkpoint-1\ndata: first batch\n\n" if cursor is None
                    else b"id: checkpoint-2\ndata: second batch\n\n")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.observe_close()
            self.server.seen.append("batch first" if cursor is None else "batch resumed")
        elif self.path == "/batch-no-progress":
            assert self.headers.get_all("Last-Event-ID") == ["saved"]
            body = b"data: data only\n\n"
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.observe_close()
            self.server.seen.append("batch no progress")
        elif self.path == "/batch-decline":
            assert "Last-Event-ID" not in self.headers
            body = b"id: declined-next\ndata: requires confirmation\n\n"
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.observe_close()
            self.server.seen.append("batch declined")
        elif self.path == "/batch-stop":
            assert "Last-Event-ID" not in self.headers
            body = b"id: stop-next\ndata: last requested batch\n\n"
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.observe_close()
            self.server.seen.append("batch confirmed stop")
        elif self.path == "/batch-reset":
            cursor = self.headers.get_all("Last-Event-ID")
            count = self.server.seen.count("batch reset")
            if count < 3:
                assert cursor == ["saved"], cursor
                body = b"data: closing this batch\n\nid:\n\n"
                label = "batch reset"
            else:
                assert count == 3 and "batch explicit fresh start" not in self.server.seen
                assert cursor is None, cursor
                body = b"id: fresh\ndata: new start\n\n"
                label = "batch explicit fresh start"
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.observe_close()
            self.server.seen.append(label)
        else:
            raise AssertionError(self.path)


def main():
    # Build before opening the peer, so a compiler delay is never counted as
    # one of the expected clients and cannot strand the next CLI invocation.
    subprocess.run(
        ["moon", "build", "examples/sse_client", "--target", "native", "--frozen", "--deny-warn"],
        cwd=ROOT, check=True, timeout=30,
    )
    executable = ROOT / "_build/native/debug/build/examples/sse_client/sse_client.exe"
    with tempfile.TemporaryDirectory(prefix="shanhai-sse-tls-") as work:
        fixture = Path(work)
        make_fixtures(fixture)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(fixture / "server.pem", fixture / "server.key")
        context.set_alpn_protocols(["http/1.1"])
        names = []
        context.set_servername_callback(lambda _, name, __: names.append(name))
        with HTTPServer(("127.0.0.1", 0), Peer) as peer, ThreadPoolExecutor(1) as workers:
            peer.socket = context.wrap_socket(peer.socket, server_side=True)
            peer.seen = []
            peer.timeout = 1

            def serve():
                deadline = time.monotonic() + 25
                while len(peer.seen) < 16 and time.monotonic() < deadline:
                    peer.handle_request()
                assert len(peer.seen) == 16, peer.seen

            future = workers.submit(serve)
            ca = str(fixture / "ca.pem")
            env = {**os.environ, "SHANHAI_SSE_TLS_ORIGIN": f"https://localhost:{peer.server_port}",
                   "SHANHAI_SSE_TLS_CA": ca}
            subprocess.run(
                ["moon", "test", "--package", "lztxwd6666/shanhai-web/client", "--target", "native",
                 "--frozen", "--deny-warn", "--file", "sse_tls_live_wbtest.mbt"],
                cwd=ROOT, env=env, check=True, timeout=20,
            )
            example = [str(executable), "--tls-ca", ca, str(peer.server_port)]
            first = subprocess.check_output(example, cwd=ROOT, text=True, timeout=20)
            assert first == "finite TLS batch\ncursor: next\n", first
            cursor = first.splitlines()[-1].removeprefix("cursor: ")
            resumed = subprocess.check_output([*example, cursor], cwd=ROOT, text=True, timeout=20)
            assert resumed == "inherited\nresumed TLS batch\ncursor: after-next\n", resumed
            future.result(timeout=15)
            assert [event for event in peer.seen if event.startswith("batch terminal")] == [
                "batch terminal checkpoint", "batch terminal 204",
            ], peer.seen
            assert names == ["localhost"] * 16, names
            reset_trace = ["batch reset", "batch reset", "batch reset", "batch explicit fresh start"]
            assert [event for event in peer.seen if event in reset_trace] == reset_trace, peer.seen
            assert [event for event in peer.seen
                    if event.startswith("batch ") and event not in reset_trace and not event.startswith("batch terminal")] == [
                "batch first", "batch resumed", "batch no progress", "batch declined", "batch confirmed stop",
            ], peer.seen
            assert [event for event in peer.seen if not event.startswith("batch ")] == [
                "stopped before TLS/HTTP EOF",
                "fixed length completed before peer EOF",
                "resumed chunked body completed before peer EOF",
                "fixed length completed before peer EOF",
                "resumed chunked body completed before peer EOF",
            ], peer.seen
    print("verified HTTPS SSE: SNI, early delivery, exact fixed/chunked completion, CLI resume and confirmed batches/no progress/decline/confirmed stop/reset")


if __name__ == "__main__":
    main()
