"""Fixed normal WebSocket peer for instrumented owned-session tests.

Only the expected small, valid session is handled; this is not a general server.
"""
import base64
from contextlib import nullcontext
import hashlib
import json
import select
from pathlib import Path
import socket
import ssl
import sys


def serve(ready: Path, mode: str) -> None:
    context = None
    names = []
    if mode in ("auth-wss", "abort-wss"):
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        certs = ready.with_suffix(".tls")
        context.load_cert_chain(certs / "server.pem", certs / "server.key")
        context.set_servername_callback(lambda _, name, __: names.append(name))
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        temporary = ready.with_suffix(".tmp")
        temporary.write_text(json.dumps({"port": listener.getsockname()[1]}))
        temporary.replace(ready)
        raw, _ = listener.accept()
        raw.settimeout(4)
        with (
            raw,
            (context.wrap_socket(raw, server_side=True) if context is not None
             else nullcontext(raw)) as peer,
            peer.makefile("rb") as stream,
        ):
            if context is not None:
                assert names == ["localhost"], names
            assert stream.readline(4096) == b"GET / HTTP/1.1\r\n"
            fields = {}
            for _ in range(16):
                line = stream.readline(4096)
                if line == b"\r\n":
                    break
                key, value = line.split(b":", 1)
                fields[key.lower()] = value.strip()
            else:
                raise AssertionError("expected end of WS opening request")
            accept = base64.b64encode(hashlib.sha1(
                fields[b"sec-websocket-key"] + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
            ).digest())
            selection = b""
            if mode == "auth-wss":
                assert fields[b"authorization"] == b"Bearer fixture-catalog"
                assert fields[b"sec-websocket-protocol"] == b"catalog.v1, catalog.v2"
                selection = b"Sec-WebSocket-Protocol: catalog.v2\r\n"
            before, after = b"", b""
            if mode == "binary-close":
                before = b"HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload; as=style\r\n\r\n"
                after = b"\x81\x05ready"
            peer.sendall(
                before + b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                b"Connection: Upgrade\r\nSec-WebSocket-Accept: " + accept + b"\r\n" + selection + b"\r\n" + after
            )

            def receive(opcode: int) -> bytes:
                first, size = stream.read(2)
                assert first == (0x80 | opcode) and 0x80 <= size <= 0x90
                size &= 0x7f
                mask, payload = stream.read(4), stream.read(size)
                assert len(mask) == 4 and len(payload) == size
                return bytes(value ^ mask[index % 4] for index, value in enumerate(payload))

            def frame(first: int, payload: bytes) -> bytes:
                return bytes([first, len(payload)]) + payload

            if mode == "auth-wss":
                assert receive(1) == b"catalog"
                peer.sendall(frame(0x81, b"catalog ready"))
                close = receive(8)
                assert close == b"\x03\xe8done"
                peer.sendall(frame(0x88, close))
                peer.unwrap().close()
                print("owned WSS: exact bearer and ordered offers, selected receipt and TLS close", flush=True)
                return
            if mode in ("abort", "abort-wss", "abort-close"):
                signal, _ = listener.accept()
                with signal:
                    signal.settimeout(4)
                    if mode == "abort-close":
                        # Pause before the ordinary echo. Signal only once the client's
                        # masked Close is on the wire, not merely scheduled.
                        assert receive(8) == b"\x03\xe8done"
                    else:
                        assert receive(1) == b"subscribe"
                        peer.sendall(frame(0x81, b"subscribed") + frame(0x89, b"reading"))
                        assert receive(10) == b"reading"
                    signal.sendall(b"+")
                    # An owner abort need not perform a TLS shutdown. Check only that no
                    # more WebSocket bytes arrive; do not assert a provider's TLS alert.
                    try:
                        last = stream.read(1)
                    except (ssl.SSLEOFError, ConnectionResetError):
                        if mode != "abort-wss":
                            raise
                        last = b""
                    assert last == b"", "unexpected WebSocket bytes after the abort barrier"
                    # Client closes this side channel only after checking the result
                    # and calling session.close(). Do not race a reconnect with a sleep.
                    assert signal.recv(1) == b""
                    assert not select.select([listener], [], [], 0)[0], "unexpected redial"
                path = "WSS (localhost SNI)" if context is not None else "WS"
                if mode == "abort-close":
                    print("owned WS close abort: one masked Close 1000/done, EOF before echo, no redial", flush=True)
                else:
                    print(f"owned {path} abort: subscribed, matching Pong during recv, no Close or redial", flush=True)
                return
            if mode == "binary-close":
                assert receive(2) == b"\x00\xffbooks"
                close = b"\x03\xe8" + "書架".encode("utf-8")
                peer.sendall(frame(0x82, b"\x01\xffbooks") + frame(0x88, close))
                assert receive(8) == close
                assert not select.select([listener], [], [], 0)[0], "unexpected extra connection"
                print("owned WS: 103/101 + greeting, exact binary payloads, echoed Unicode Close 1000", flush=True)
                return
            assert mode == "ping"
            assert receive(1) == b"start"
            peer.sendall(b"".join(frame(first, payload) for first, payload in [
                (0x81, b"armed"), (0x81, b"queued first"),
                (0x81, b"queued second"), (0x01, b"green "),
            ]))
            ping = receive(9)
            assert len(ping) == 8
            peer.sendall(frame(0x8a, ping))
            assert receive(1) == b"finish"
            peer.sendall(frame(0x80, b"tea"))
            close = receive(8)
            assert close == b"\x03\xe8"
            peer.sendall(frame(0x88, close))
            assert stream.read(1) == b"", "expected transport EOF after Close"
            assert not select.select([listener], [], [], 0)[0], "unexpected redial"
    print("owned WS Ping peer: exact FIFO/fragment sequence, echoed Pong, Close 1000 and EOF", flush=True)


if __name__ == "__main__":
    serve(Path(sys.argv[1]), sys.argv[2] if len(sys.argv) == 3 else "ping")
