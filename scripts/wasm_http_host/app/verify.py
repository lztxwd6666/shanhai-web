"""Send real HTTP requests to one socket-free Shanhai App on linear Wasm."""
import base64
from contextlib import contextmanager
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import select
import subprocess
from threading import Thread
import time


HERE = Path(__file__).resolve().parent
BODY_LIMIT = 4096


def build():
    result = subprocess.run(
        ["moon", "build", ".", "--target", "wasm", "--release", "--frozen",
         "--deny-warn", "--output-json", "-j", "1"],
        cwd=HERE, stdout=subprocess.PIPE, check=False, timeout=90,
    )
    if result.returncode:
        raise RuntimeError(result.stdout.decode(errors="replace"))
    records = (json.loads(line) for line in result.stdout.splitlines())
    artifact, = (item["path"] for item in records
                 if item.get("$message_type") == "artifact"
                 and item.get("target_backend") == "wasm"
                 and item.get("package") == "local/wasm-app-host")
    return artifact


def read_reply(pipe):
    frame = bytearray()
    deadline = time.monotonic() + 8
    while not frame.endswith(b"\n"):
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([pipe], [], [], remaining)[0]:
            raise TimeoutError("Wasm guest did not finish its response")
        chunk = os.read(pipe.fileno(), 8192)
        if not chunk or len(frame) + len(chunk) > 8192:
            raise ValueError("missing or oversized guest response")
        frame.extend(chunk)
    return json.loads(frame)


class Bridge(BaseHTTPRequestHandler):
    """Only this trusted local fixture owns HTTP sockets and wire framing."""

    timeout = 5

    def dispatch(self):
        if len(self.path) > 512 or self.headers.get("Transfer-Encoding") is not None:
            self.send_error(400)
            return
        lengths = self.headers.get_all("Content-Length") or ["0"]
        if len(lengths) != 1 or not lengths[0].isascii() or not lengths[0].isdigit():
            self.send_error(400)
            return
        if len(lengths[0]) > 5 or int(lengths[0]) > BODY_LIMIT:
            self.send_error(413)
            return
        body = self.rfile.read(int(lengths[0]))
        if len(body) != int(lengths[0]):
            self.send_error(400)
            return
        request = {"verb": self.command, "target": self.path,
                   "media": self.headers.get("Content-Type", ""),
                   "body": base64.b64encode(body).decode("ascii")}
        frame = json.dumps(request).encode("ascii")
        if len(frame) > 8192:
            self.send_error(431)
            return
        child = self.server.guest
        child.stdin.write(len(frame).to_bytes(2, "big") + frame)
        child.stdin.flush()
        reply = read_reply(child.stdout)
        data = base64.b64decode(reply["body"], validate=True)
        # HTTPResponse.read() hides body bytes for HEAD and bodyless statuses.
        # Check what the guest produced, before framing the response on the wire.
        if (self.command == "HEAD" or reply["status"] in {204, 304}) and data:
            raise ValueError("guest produced bytes for a bodyless response")
        self.send_response(reply["status"])
        for name, value in reply["headers"]:
            if name not in {"Content-Type", "Allow", "Location"}:
                raise ValueError("unexpected fixture response header: " + name)
            self.send_header(name, value)
        if self.command == "HEAD":
            if reply.get("head_length") is not None:
                self.send_header("Content-Length", str(reply["head_length"]))
        elif reply["status"] not in {204, 304}:
            self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_DELETE = do_HEAD = do_OPTIONS = dispatch

    def log_message(self, *_):
        pass


@contextmanager
def running_host(artifact):
    with subprocess.Popen(["moonrun", "--policy", str(HERE / "no-net.json"), artifact],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as guest:
        try:
            with HTTPServer(("127.0.0.1", 0), Bridge) as server:
                server.guest = guest
                thread = Thread(target=server.serve_forever)
                thread.start()
                try:
                    yield server.server_address
                except BaseException:
                    # Wake a handler blocked on a guest pipe before waiting for it.
                    if guest.poll() is None:
                        guest.kill()
                    raise
                finally:
                    server.shutdown()
                    thread.join(timeout=5)
            guest.stdin.close()
            if guest.wait(timeout=5):
                raise RuntimeError("Wasm guest did not exit cleanly at EOF")
        except BaseException:
            if guest.poll() is None:
                guest.kill()
            # Buffered pipe data may remain after the failed write. Keep the
            # original exception rather than letting Popen.__exit__ mask it.
            try:
                guest.stdin.close()
            except BrokenPipeError:
                pass
            raise
        finally:
            if guest.poll() is None:
                guest.kill()
                guest.wait(timeout=5)


def exchange(address, method, target, body, media):
    conn = HTTPConnection(*address, timeout=10)
    try:
        conn.request(method, target, body, {"Content-Type": media})
        reply = conn.getresponse()
        return (reply.status, reply.getheader("Location"), reply.getheader("Allow"),
                reply.getheader("Content-Type"), reply.read(), reply.getheader("Content-Length"))
    finally:
        conn.close()


def main():
    prefix = b"\x00" + "山海\n".encode() + b"\xff"
    note = prefix + b"#" * (BODY_LIMIT - len(prefix))
    text = "text/plain; charset=utf-8"
    binary = "application/octet-stream"
    cases = [
        ("POST", "/notes", note, "text/plain", (415, None, None, text, b"expected application/octet-stream")),
        ("POST", "/notes", note, binary, (201, "/notes/1", None, text, b"created")),
        ("POST", "/notes", b"different", binary, (409, None, None, text, b"note exists")),
        ("GET", "/notes/1", b"", binary, (200, None, None, binary, note)),
        ("HEAD", "/notes/1", b"", binary, (200, None, None, binary, b"")),
        ("OPTIONS", "/notes/1", b"", binary, (204, None, "GET, HEAD, OPTIONS", None, b"")),
        ("DELETE", "/notes/1", b"", binary, (405, None, "GET, HEAD, OPTIONS", text, b"method not allowed")),
        ("GET", "/missing", b"", binary, (404, None, None, text, b"not found")),
    ]
    with running_host(build()) as address:
        for method, target, body, media, expected in cases:
            length = len(note) if method == "HEAD" else len(expected[-1])
            expected = (*expected, None if expected[0] == 204 else str(length))
            actual = exchange(address, method, target, body, media)
            if actual != expected:
                raise ValueError(f"{method} {target}: expected {expected!r}, got {actual!r}")
    print(f"PASS: one linear-Wasm App served {len(cases)} loopback requests; guest exited on EOF.")


if __name__ == "__main__":
    main()
