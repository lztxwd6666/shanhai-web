#!/usr/bin/env python3
"""Verify direct trusted HTTP/1.1 subscription EOF and resume on loopback."""

from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import subprocess
import sys
from threading import Thread

CURSORS = [["seed"], ["next"], ["next"], None]
BODIES = [
    b"id: next\ndata: first\n\nid: unfinished\n",
    b": heartbeat\n\n",
    b"id:\ndata: reset\n\n",
    None,
]


class Peer(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        self.close_connection = True
        try:
            index = len(self.server.seen)
            assert index < len(CURSORS), "unexpected reconnect after 204"
            assert self.path == "/finite"
            assert self.headers.get("Host") == f"127.0.0.1:{self.server.server_port}"
            assert self.headers.get_all("Last-Event-ID") == CURSORS[index]
            assert self.headers.get_all("Accept") == ["text/event-stream"]
            assert self.headers.get_all("Connection") == ["close"]
            assert self.headers.get("Cookie") is None
            body = BODIES[index]
            self.server.seen.append(self.headers.get_all("Last-Event-ID"))
            self.send_response_only(204 if body is None else 200)
            self.send_header("Connection", "close")
            if body is not None:
                self.send_header("Content-Type", "text/event-stream")
            # A plain 200 uses neither Content-Length nor Transfer-Encoding:
            # closing the response's TCP connection is its HTTP delimiter.
            self.end_headers()
            if body is not None:
                self.wfile.write(body)
                self.wfile.flush()
        except Exception as err:
            self.server.errors.append(err)
            raise


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: sse_plain_subscription_smoke.py <sse_client executable>")
    binary = Path(sys.argv[1]).resolve(strict=True)
    with HTTPServer(("127.0.0.1", 0), Peer) as peer:
        peer.seen = []
        peer.errors = []
        worker = Thread(target=peer.serve_forever, daemon=True)
        worker.start()
        try:
            result = subprocess.run(
                [str(binary), "--subscribe", str(peer.server_port), "seed"],
                capture_output=True, text=True, timeout=7, check=False,
            )
            if peer.errors:
                raise peer.errors[0]
            assert result.returncode == 0, (peer.seen, result.stdout, result.stderr)
            assert result.stderr == "", result.stderr
            assert peer.seen == CURSORS, peer.seen
            assert result.stdout == (
                "next: first\n: reset\nresponses: 4\ncursor: (none)\nserver stopped\n"
            ), result.stdout
        finally:
            peer.shutdown()
            worker.join(timeout=2)
    print("verified plain HTTP/1.1: orderly EOF, heartbeat reconnect, exact cursor resume/reset and terminal 204")


if __name__ == "__main__":
    main()
