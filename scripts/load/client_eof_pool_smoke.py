#!/usr/bin/env python3
"""Check one ordinary EOF response, then a persistent catalog exchange on loopback."""
from __future__ import annotations

import http.server
import os
from pathlib import Path
import subprocess
import threading

ROOT = Path(__file__).resolve().parents[2]


class CatalogPeer(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def setup(self):
        super().setup()
        self.connection.settimeout(5)

    def log_message(self, _format, *args):
        pass

    def record(self):
        self.server.receipt.append((self.command, self.path, self.client_address[1]))

    def begin(self, status, fields=()):
        self.send_response(status)
        self.send_header("X-Fixture-Connection", str(self.client_address[1]))
        for name, value in fields:
            self.send_header(name, value)
        self.end_headers()

    def do_GET(self):
        self.record()
        if self.path == "/catalog/snapshot":
            # A normal HTTP/1.0 response has default close semantics. Its only
            # body delimiter is the connection end; no synthetic close header.
            self.protocol_version = "HTTP/1.0"
            self.close_connection = True
            self.begin(200, (("Content-Type", "text/plain"),))
            self.wfile.write(b"books")
        elif self.path == "/catalog/status":
            self.begin(204)
        elif self.path == "/catalog/cache" and self.headers.get("If-None-Match") == '"v1"':
            self.begin(304, (("ETag", '"v1"'),))
        elif self.path == "/catalog/readback" and self.server.saved == b"title=Oak":
            self.begin(200, (("Transfer-Encoding", "chunked"),))
            self.wfile.write(b"6\r\ntitle=\r\n3\r\nOak\r\n0\r\n\r\n")
        elif self.path == "/catalog/final":
            self.begin(200, (("Content-Length", "4"),))
            self.wfile.write(b"done")
        else:
            self.begin(400, (("Content-Length", "0"),))

    def do_HEAD(self):
        self.record()
        self.begin(200 if self.path == "/catalog/metadata" else 404)

    def do_POST(self):
        self.record()
        if self.path != "/catalog/save" or self.headers.get("Content-Length") != "9":
            self.begin(400, (("Content-Length", "0"),))
            return
        body = self.rfile.read(9)
        if self.server.saved is not None or body != b"title=Oak":
            self.begin(400, (("Content-Length", "0"),))
            return
        self.server.saved = body
        self.begin(200, (("Content-Length", "9"),))
        self.wfile.write(body)


def main() -> int:
    with http.server.HTTPServer(("127.0.0.1", 0), CatalogPeer) as peer:
        peer.receipt = []
        peer.saved = None
        thread = threading.Thread(target=peer.serve_forever, daemon=True)
        thread.start()
        try:
            env = {**os.environ, "SHANHAI_EOF_POOL_ORIGIN": f"http://127.0.0.1:{peer.server_port}"}
            result = subprocess.run([
                "moon", "test", "client", "--target", "native", "--frozen", "--deny-warn",
                "--filter", "legacy EOF catalog response retires before ordinary POST",
            ], cwd=ROOT, env=env, check=False, timeout=180)
            print("peer receipt:", peer.receipt)
            if result.returncode:
                return result.returncode
            expected = [
                ("GET", "/catalog/snapshot"), ("POST", "/catalog/save"),
                ("HEAD", "/catalog/metadata"), ("GET", "/catalog/status"),
                ("GET", "/catalog/cache"), ("GET", "/catalog/readback"),
                ("GET", "/catalog/final"),
            ]
            if [entry[:2] for entry in peer.receipt] != expected or peer.saved != b"title=Oak":
                raise SystemExit("missing exact seven-request receipt")
            connections = [entry[2] for entry in peer.receipt]
            if connections[0] == connections[1] or any(c != connections[1] for c in connections[2:]):
                raise SystemExit("unexpected keep-alive connection identities")
            print("verified one EOF-delimited GET, one POST on a fresh socket, then five reused requests")
            return 0
        finally:
            peer.shutdown()
            thread.join(timeout=6)


if __name__ == "__main__":
    raise SystemExit(main())
