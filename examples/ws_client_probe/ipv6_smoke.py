#!/usr/bin/env python3
"""Independent standard-library numeric IPv6 and IPv4-only localhost WS peers."""
import base64
import hashlib
from contextlib import ExitStack
from pathlib import Path
import select
import socket
import subprocess
import sys
import zlib

GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
MODES = ("owned-ipv6", "owned-ipv6-protocol", "owned-ipv6-deflate")


def send_frame(peer, opcode, payload):
    assert len(payload) < 126
    peer.sendall(bytes([0x80 | opcode, len(payload)]) + payload)


def receive_frame(stream, opcode, *, compressed=False):
    head = stream.read(2)
    assert len(head) == 2, head
    assert (head[0] & ~0x40) == (0x80 | opcode), head
    rsv1 = bool(head[0] & 0x40)
    assert not rsv1 or (compressed and opcode == 1), head
    assert head[1] & 0x80 and (head[1] & 0x7f) < 126, head
    mask = stream.read(4)
    size = head[1] & 0x7f
    payload = stream.read(size)
    assert len(mask) == 4 and len(payload) == size
    decoded = bytes(value ^ mask[i % 4] for i, value in enumerate(payload))
    if rsv1:
        decoded = zlib.decompressobj(-15).decompress(decoded + b"\x00\x00\xff\xff")
    return decoded


def exchange(peer, port, mode):
    with peer.makefile("rb") as stream:
        assert stream.readline(4096) == b"GET /catalog?topic=books HTTP/1.1\r\n"
        fields = {}
        for _ in range(16):
            line = stream.readline(4096)
            if line == b"\r\n":
                break
            name, value = line.split(b":", 1)
            fields.setdefault(name.lower(), []).append(value.strip())
        else:
            raise AssertionError("expected one complete opening")
        authority = "localhost" if mode == "owned-localhost" else "[::1]"
        assert fields[b"host"] == [f"{authority}:{port}".encode()], fields
        assert fields[b"upgrade"] == [b"websocket"], fields
        assert fields[b"connection"][0].lower() == b"upgrade", fields
        assert fields[b"sec-websocket-version"] == [b"13"], fields
        assert b"authorization" not in fields, fields
        key, = fields[b"sec-websocket-key"]
        assert len(base64.b64decode(key, validate=True)) == 16
        accept = base64.b64encode(hashlib.sha1(key + GUID).digest())
        selection = b""
        if mode == "owned-ipv6-protocol":
            assert fields[b"sec-websocket-protocol"] == [b"catalog.v2"], fields
            selection = b"Sec-WebSocket-Protocol: catalog.v2\r\n"
        else:
            assert b"sec-websocket-protocol" not in fields, fields
        if mode == "owned-ipv6-deflate":
            offer, = fields[b"sec-websocket-extensions"]
            assert {part.strip() for part in offer.split(b";")} == {
                b"permessage-deflate", b"client_no_context_takeover",
                b"server_no_context_takeover",
            }, offer
            selection += (
                b"Sec-WebSocket-Extensions: permessage-deflate; "
                b"server_no_context_takeover; client_no_context_takeover\r\n"
            )
        else:
            assert b"sec-websocket-extensions" not in fields, fields
        peer.sendall(
            b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
            b"Connection: Upgrade\r\nSec-WebSocket-Accept: " + accept +
            b"\r\n" + selection + b"\r\n"
        )
        send_frame(peer, 1, b"ready")
        assert receive_frame(stream, 1, compressed=mode == "owned-ipv6-deflate") == b"catalog"
        send_frame(peer, 1, b"catalog ready")
        close = receive_frame(stream, 8)
        assert close == b"\x03\xe8done", close
        send_frame(peer, 8, close)
        assert stream.read(1) == b"", "expected transport EOF after Close"


def verify(binary, mode):
    localhost = mode == "owned-localhost"
    with ExitStack() as stack:
        listener = stack.enter_context(
            socket.socket(socket.AF_INET if localhost else socket.AF_INET6)
        )
        host = "127.0.0.1" if localhost else "::1"
        if localhost:
            # Reserve the identical IPv6 port without listening. A first
            # ::1 connect fails locally, never reaching an unrelated service.
            reserved = stack.enter_context(socket.socket(socket.AF_INET6))
            reserved.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            reserved.bind(("::1", 0))
            listener.bind((host, reserved.getsockname()[1]))
        else:
            listener.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
            listener.bind((host, 0))
        listener.listen(1)
        port = listener.getsockname()[1]
        with subprocess.Popen(
            [str(binary), str(port), mode], stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True,
        ) as client:
            try:
                ready, _, _ = select.select([listener], [], [], 3)
                if not ready:
                    stdout, stderr = client.communicate(timeout=3)
                    raise AssertionError(("no owned connection", client.returncode, stdout, stderr))
                peer, addr = listener.accept()
                with peer:
                    peer.settimeout(4)
                    assert addr[0] == host, addr
                    exchange(peer, port, mode)
                stdout, stderr = client.communicate(timeout=5)
                assert client.returncode == 0, (stdout, stderr)
                endpoint = "localhost" if localhost else "IPv6"
                assert stdout == f"verified owned WS {endpoint} greeting, catalog reply and Close\n"
                assert stderr == "", stderr
                assert not select.select([listener], [], [], 0)[0], "unexpected extra dial"
            finally:
                if client.poll() is None:
                    client.kill()
                    client.wait()
        if localhost:
            print("owned-localhost: one IPv4-only opening, exact localhost Host, receipt and Close")
        else:
            print(f"{mode}: one IPv6-only opening, exact bracketed Host, receipt and Close")


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3) or (len(sys.argv) == 3 and sys.argv[2] != "--localhost"):
        raise SystemExit("usage: ipv6_smoke.py <ws_client_probe executable> [--localhost]")
    executable = Path(sys.argv[1]).resolve(strict=True)
    modes = ("owned-localhost",) if len(sys.argv) == 3 else MODES
    for mode in modes:
        verify(executable, mode)
