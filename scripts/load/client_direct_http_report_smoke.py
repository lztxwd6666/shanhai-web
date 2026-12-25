#!/usr/bin/env python3
"""Verify small streamed reports against an independent, owned HTTP/1.1 peer."""
from __future__ import annotations

import http.server
import os
from pathlib import Path
import subprocess
import threading

ROOT = Path(__file__).resolve().parents[2]


class ReportPeer(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def setup(self):
        super().setup()
        self.connection.settimeout(5)

    def log_message(self, _format, *args):
        pass

    def begin(self, status, fields):
        self.send_response(status)
        for name, value in fields:
            self.send_header(name, value)
        self.end_headers()

    def reply(self, status, body=b"", fields=()):
        self.begin(status, (*fields, ("Content-Length", str(len(body)))))
        self.wfile.write(body)

    def do_GET(self):
        self.server.receipts.append((
            self.path, self.headers.get("Accept"), self.headers.get("Cookie"),
            self.headers.get("Authorization"), self.headers.get("Proxy-Authorization"),
            self.client_address[1], self.headers.get("Connection"),
        ))
        if any(self.headers.get(name) is not None for name in
               ("Cookie", "Authorization", "Proxy-Authorization")):
            return self.reply(400)
        for mode in ("fixed", "chunked"):
            if self.path == f"/reports/download?mode={mode}":
                if self.headers.get("Accept") != "text/csv":
                    return self.reply(400)
                return self.report(mode)
            if self.path == f"/reports/received?mode={mode}":
                self.reply(200, b"first report piece received")
                self.wfile.flush()
                self.server.received[mode].set()
                return
        if self.path == "/reports/redirect":
            return self.reply(303, fields=(("Location", "/reports/next"),))
        self.reply(404)

    def report(self, mode):
        framing = ("Content-Length", "20480") if mode == "fixed" else (
            "Transfer-Encoding", "chunked")
        self.begin(200, (("Content-Type", "text/csv"),
                         ("Set-Cookie", "theme=changed; Path=/"), framing))
        self.piece(mode, b"a" * 10240)
        self.wfile.flush()
        # A normal app-level receipt gates the second finite piece, so this
        # detects buffering instead of incremental delivery.
        if not self.server.received[mode].wait(4):
            self.close_connection = True
            return
        self.piece(mode, b"b" * 10240)
        if mode == "chunked":
            self.wfile.write(b"0\r\n\r\n")

    def piece(self, mode, data):
        if mode == "fixed":
            self.wfile.write(data)
        else:
            self.wfile.write(f"{len(data):x}\r\n".encode() + data + b"\r\n")


def main() -> int:
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), ReportPeer) as peer:
        peer.receipts = []
        peer.received = {mode: threading.Event() for mode in ("fixed", "chunked")}
        thread = threading.Thread(target=peer.serve_forever, daemon=True)
        thread.start()
        try:
            env = {**os.environ, "SHANHAI_DIRECT_HTTP_REPORT_ORIGIN":
                   f"http://127.0.0.1:{peer.server_port}"}
            result = subprocess.run([
                "moon", "test", "client", "--target", "native", "--frozen", "--deny-warn",
                "--filter", "direct trusted HTTP response stream delivers*",
            ], cwd=ROOT, env=env, check=False, timeout=180)
            print("independent peer receipt:", peer.receipts, flush=True)
            if result.returncode:
                return result.returncode
            expected = [
                ("/reports/download?mode=fixed", "text/csv"),
                ("/reports/received?mode=fixed", None),
                ("/reports/download?mode=chunked", "text/csv"),
                ("/reports/received?mode=chunked", None),
                ("/reports/redirect", None),
            ]
            if [entry[:2] for entry in peer.receipts] != expected or not all(
                e[2:5] == (None, None, None) for e in peer.receipts
            ):
                raise SystemExit("wrong request count, target, or origin headers")
            if len({e[5] for e in peer.receipts}) != 5 or any(
                peer.receipts[i][6] != "close" for i in (0, 2, 4)
            ):
                raise SystemExit("unexpected connection reuse")
            print("verified fixed and chunked 20 KiB reports with early receipts, "
                  "exact cap, no credentials, and no redirect follow")
            return 0
        finally:
            peer.shutdown()
            thread.join(timeout=6)


if __name__ == "__main__":
    raise SystemExit(main())
