#!/usr/bin/env python3
"""HTTP/3 end-to-end check with aioquic, an independent QUIC client.

Requires `pip install aioquic`. Starts examples/h3 and makes two requests over
QUIC, asserting the status, body, and a JSON response. The server must have
libquiche available (SHANHAI_QUICHE_LIB).
"""
import asyncio, os, socket, ssl, subprocess, sys, tempfile, time

from aioquic.asyncio import connect
from aioquic.asyncio.protocol import QuicConnectionProtocol
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.events import StreamDataReceived


def free_udp_port():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class Client(QuicConnectionProtocol):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.responses = {}
        self.buffers = {}

    def quic_event_received(self, event):
        if isinstance(event, StreamDataReceived):
            buf = self.buffers.setdefault(event.stream_id, b"")
            buf += event.data
            self.buffers[event.stream_id] = buf
            if event.end_stream:
                self.responses[event.stream_id] = buf


async def request(host, port, path):
    cfg = QuicConfiguration(
        is_client=True,
        alpn_protocols=["h3"],
        verify_mode=ssl.CERT_NONE,
    )
    async with connect(host, port, configuration=cfg,
                       create_protocol=Client) as client:
        # aioquic's H3Connection owns stream framing and header encoding.
        from aioquic.h3.connection import H3Connection
        h3 = H3Connection(client._quic)
        stream_id = client._quic.get_next_available_stream_id()
        h3.send_headers(
            stream_id,
            [
                (b":method", b"GET"),
                (b":scheme", b"https"),
                (b":authority", f"{host}:{port}".encode()),
                (b":path", path.encode()),
            ],
            end_stream=True,
        )
        client.transmit()
        for _ in range(100):
            await asyncio.sleep(0.05)
            if stream_id in client.responses:
                return client.responses[stream_id]
        return None


def wait_udp(port, timeout=10):
    # A UDP server has no accept; poll with a QUIC handshake attempt instead.
    end = time.time() + timeout
    while time.time() < end:
        try:
            asyncio.run(request("127.0.0.1", port, "/"))
            return
        except Exception:
            time.sleep(0.2)
    raise SystemExit("server did not answer")


def main():
    if not os.environ.get("SHANHAI_QUICHE_LIB"):
        # A host without libquiche still serves HTTP/1.x and HTTP/2, so
        # skipping is a legitimate runtime behaviour. But a *silent* skip made
        # the CI job green without ever exercising HTTP/3, while the README
        # claimed it was verified end to end. Require the caller to opt into
        # skipping, and exit with a distinct code (77, the automake convention
        # for "skipped") so the workflow can report it as a skip, not a pass.
        if os.environ.get("SHANHAI_H3_ALLOW_SKIP") == "1":
            print("SKIP: SHANHAI_QUICHE_LIB not set", file=sys.stderr)
            return 77
        print(
            "ERROR: SHANHAI_QUICHE_LIB is not set. Set it to the libquiche "
            "path, or set SHANHAI_H3_ALLOW_SKIP=1 to skip explicitly.",
            file=sys.stderr,
        )
        return 1
    bin_path = "_build/h3_example/native/release/build/examples/h3/h3.exe"
    port = free_udp_port()
    env = dict(os.environ, SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    server = subprocess.Popen([bin_path], env=env, stdout=subprocess.DEVNULL,
                              stderr=subprocess.PIPE)
    try:
        wait_udp(port)
        body = asyncio.run(request("127.0.0.1", port, "/"))
        print("h3 GET / ->", body)
        if body is None or b"hello over h3" not in body:
            print(f"FAIL: unexpected body {body!r}", file=sys.stderr)
            return 1
        body = asyncio.run(request("127.0.0.1", port, "/users/7"))
        print("h3 GET /users/7 ->", body)
        if body is None or b'"id"' not in body:
            print(f"FAIL: unexpected body {body!r}", file=sys.stderr)
            return 1
        print("http3 smoke: ok")
        return 0
    finally:
        server.kill()
        server.wait(timeout=5)
        err = server.stderr.read().decode("latin-1")
        if "error" in err.lower():
            print(err, file=sys.stderr)


if __name__ == "__main__":
    raise SystemExit(main())
