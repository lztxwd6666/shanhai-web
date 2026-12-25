#!/usr/bin/env python3
"""Verify small streamed reports against an independent, owned HTTP/1.1 peer."""
from __future__ import annotations

import argparse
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

    def record(self):
        self.server.receipts.append((
            self.path, self.headers.get("Accept"), self.headers.get("Cookie"),
            self.headers.get("Authorization"), self.headers.get("Proxy-Authorization"),
            self.client_address[1], self.headers.get("Connection"), self.command,
        ))
        return not any(self.headers.get(name) is not None for name in
                       ("Cookie", "Authorization", "Proxy-Authorization"))

    def do_GET(self):
        if not self.record():
            return self.reply(400)
        for mode in ("fixed", "chunked"):
            if self.path == f"/reports/download?mode={mode}":
                if self.headers.get("Accept") != "text/csv":
                    return self.reply(400)
                return self.report(mode)
            if self.path in (f"/reports/received?mode={mode}",
                             f"/exchange/release?mode={mode}"):
                self.reply(200, b"first report piece received")
                self.wfile.flush()
                self.server.received[mode].set()
                return
            if self.path == f"/exchange/first?mode={mode}":
                if not self.server.first_upload[mode].wait(4):
                    return self.reply(400)
                return self.reply(200, b"first request piece received")
        if self.path == "/reports/redirect":
            return self.reply(303, fields=(("Location", "/reports/next"),))
        self.reply(404)

    def do_POST(self):
        if not self.record() or self.headers.get("Content-Type") != "text/plain":
            return self.reply(400)
        if self.path == "/exchange/redirect":
            if self.headers.get("Content-Length") != "4":
                return self.reply(400)
            self.server.uploads[self.path] = self.rfile.read(4)
            return self.reply(303, fields=(("Location", "/exchange/next"),))
        for mode in ("fixed", "chunked"):
            if self.path == f"/exchange/report?mode={mode}":
                if (self.headers.get("Content-Length") != "12" or
                        self.headers.get("Accept") != "text/csv"):
                    return self.reply(400)
                first = self.rfile.read(6)
                if first != b"first ":
                    return self.reply(400)
                self.server.first_upload[mode].set()
                body = first + self.rfile.read(6)
                self.server.uploads[self.path] = body
                if body != b"first second":
                    return self.reply(400)
                return self.report(mode)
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exchange", action="store_true", help="test streamed POST then report")
    args = parser.parse_args()
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), ReportPeer) as peer:
        peer.receipts = []
        peer.received = {mode: threading.Event() for mode in ("fixed", "chunked")}
        peer.first_upload = {mode: threading.Event() for mode in ("fixed", "chunked")}
        peer.uploads = {}
        thread = threading.Thread(target=peer.serve_forever, daemon=True)
        thread.start()
        try:
            env = {**os.environ, "SHANHAI_DIRECT_HTTP_REPORT_ORIGIN":
                   f"http://127.0.0.1:{peer.server_port}"}
            result = subprocess.run([
                "moon", "test", "client", "--target", "native", "--frozen", "--deny-warn",
                "--filter", ("direct trusted HTTP streaming POST exchange owns*"
                             if args.exchange else
                             "direct trusted HTTP response stream delivers*"),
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
            private = (0, 2, 4)
            methods = ["GET"] * 5
            if args.exchange:
                expected = [
                    ("/exchange/report?mode=fixed", "text/csv"),
                    ("/exchange/first?mode=fixed", None),
                    ("/exchange/release?mode=fixed", None),
                    ("/exchange/report?mode=chunked", "text/csv"),
                    ("/exchange/first?mode=chunked", None),
                    ("/exchange/release?mode=chunked", None),
                    ("/exchange/redirect", None),
                ]
                private = (0, 3, 6)
                methods = ["POST", "GET", "GET", "POST", "GET", "GET", "POST"]
                if peer.uploads != {
                    "/exchange/report?mode=fixed": b"first second",
                    "/exchange/report?mode=chunked": b"first second",
                    "/exchange/redirect": b"save",
                }:
                    raise SystemExit("wrong upload receipt")
            if ([entry[:2] for entry in peer.receipts] != expected or
                    [e[7] for e in peer.receipts] != methods or not all(
                        e[2:5] == (None, None, None) for e in peer.receipts)):
                raise SystemExit("wrong request count, target, or origin headers")
            private_ports = {peer.receipts[i][5] for i in private}
            if len(private_ports) != len(private) or any(
                peer.receipts[i][6] != "close" for i in private
            ) or any(e[5] in private_ports for i, e in enumerate(peer.receipts)
                     if i not in private):
                raise SystemExit("unexpected private connection reuse")
            if not args.exchange and len({e[5] for e in peer.receipts}) != 5:
                raise SystemExit("unexpected connection reuse")
            print("verified fixed and chunked 20 KiB reports with early receipts, "
                  "exact cap, no credentials, and no redirect follow" +
                  (", exact upload bytes and no producer replay" if args.exchange else ""))
            return 0
        finally:
            peer.shutdown()
            thread.join(timeout=6)


if __name__ == "__main__":
    raise SystemExit(main())
