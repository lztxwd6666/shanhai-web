#!/usr/bin/env python3
"""Run the real Client against a fixed loopback-only Python forwarding fixture."""

from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import os
import subprocess


PATH = "/books//daily?kind=a/b"
START = "/start?kind=a/b"
EXPECTED = [
    ("GET", START), ("GET", PATH), ("HEAD", PATH),
    ("GET", PATH), ("GET", "/capitalized"), ("GET", "/edition"),
    ("GET", "/cross"), ("GET", "/close"),
]


def authority_for(origin, path):
    if path == "/capitalized":
        return f"catalog.test:{origin.server_port}"
    if path == "/edition":
        return f"CATALOG.test:{origin.server_port}"
    return origin.authority


class Peer(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.exchange()

    do_HEAD = do_GET


class Origin(Peer):
    def exchange(self):
        method, path = self.command, self.path
        self.server.seen.append((method, path))
        assert (method, path) in EXPECTED and path != "/close"
        assert self.headers["Host"] == authority_for(self.server, path)
        assert "Cookie" not in self.headers
        if path in (START, "/capitalized", "/cross"):
            self.send_response(302)
            self.send_header("Content-Length", "0")
            if path == "/capitalized":
                target = f"//{authority_for(self.server, '/edition')}/edition"
            else:
                target = PATH if path == START else "http://127.0.0.1:1/catalog"
            self.send_header("Location", target)
            self.send_header("Set-Cookie", "theme=light")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", "5")
        self.end_headers()
        if method != "HEAD":
            self.wfile.write(b"books")


class Forwarder(Peer):
    protocol_version = "HTTP/1.1"

    def exchange(self):
        self.close_connection = True
        origin = self.server.origin
        # Match whole target bytes against constants; never dial URL input.
        method, path = EXPECTED[len(self.server.seen)]
        authority = authority_for(origin, path)
        assert self.raw_requestline == f"{method} http://{authority}{path} HTTP/1.1\r\n".encode()
        assert list(self.headers.items()) == [("Host", authority)]
        self.server.seen.append((method, path))
        if path == "/close":
            return
        conn = HTTPConnection("127.0.0.1", origin.server_port, timeout=2)
        try:
            conn.request(method, path, headers={"Host": authority})
            upstream = conn.getresponse()
            body = upstream.read()
            self.send_response_only(upstream.status)
            for name, value in upstream.getheaders():
                if name.lower() not in ("server", "date", "content-length"):
                    self.send_header(name, value)
            if path == PATH and method == "GET":
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                assert body == b"books"
                self.wfile.write(b"2\r\nbo\r\n3\r\noks\r\n0\r\n\r\n")
            else:
                self.send_header("Content-Length", upstream.getheader("Content-Length"))
                self.end_headers()
                self.wfile.write(body)
        finally:
            conn.close()


def main():
    root = Path(__file__).resolve().parents[2]
    with HTTPServer(("127.0.0.1", 0), Origin) as origin, HTTPServer(
        ("127.0.0.1", 0), Forwarder
    ) as proxy, ThreadPoolExecutor(2) as workers:
        origin.authority = f"127.0.0.1:{origin.server_port}"
        proxy.origin = origin
        origin.seen, proxy.seen = [], []
        origin_job = workers.submit(origin.serve_forever)
        proxy_job = workers.submit(proxy.serve_forever)
        try:
            subprocess.run(
                ["moon", "test", "client/default_forward_proxy_wbtest.mbt",
                 "--target", "native", "--deny-warn", "-j", "2"],
                cwd=root, check=True, timeout=120,
                env={**os.environ, "SHANHAI_FORWARD_FIXTURE_PROXY": str(proxy.server_port),
                     "SHANHAI_FORWARD_FIXTURE_ORIGIN": str(origin.server_port)},
            )
            assert proxy.seen == EXPECTED, proxy.seen
            assert origin.seen == EXPECTED[:-1], origin.seen
        finally:
            proxy.shutdown()
            origin.shutdown()
            proxy_job.result()
            origin_job.result()
    print("forward proxy: verified exact eight exchanges against fixed loopback origin")


if __name__ == "__main__":
    main()
