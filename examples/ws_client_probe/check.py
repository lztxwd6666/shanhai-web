"""Verify the fixed MoonBit probe against an installed Python websockets peer."""

import asyncio
import os
from pathlib import Path
import ssl
import sys
import tempfile

from websockets.asyncio.server import serve
from websockets.extensions.base import Extension
from websockets.extensions.permessage_deflate import ServerPerMessageDeflateFactory
from websockets.frames import Opcode

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts/load'))
from client_default_loopback import make_fixtures


async def check(executable, peer_closes):
    expected_reason = "catalog complete" if peer_closes else ""
    peer_result = asyncio.get_running_loop().create_future()

    async def peer(connection):
        message = await connection.recv()
        if message != "書架 café":
            peer_result.set_result((message, None, None))
            await connection.close()
            return
        await connection.send("saved: " + message)
        if peer_closes:
            await connection.close(code=1000, reason=expected_reason)
        else:
            await connection.wait_closed()
        peer_result.set_result((message, connection.close_code, connection.close_reason))

    async with serve(
        peer, "127.0.0.1", 0, compression=None, ping_interval=None, close_timeout=1
    ) as listener:
        port = listener.sockets[0].getsockname()[1]
        mode = ["peer-close"] if peer_closes else []
        child = await asyncio.create_subprocess_exec(executable, str(port), *mode)
        try:
            async with asyncio.timeout(6):
                status = await child.wait()
                if status:
                    raise RuntimeError(f"probe exited with status {status}")
                message, code, reason = await peer_result
                if message != "書架 café":
                    raise RuntimeError(f"peer saw unexpected text: {message!r}")
                if (code, reason) != (1000, expected_reason):
                    raise RuntimeError(
                        f"peer recorded Close {(code, reason)!r}, "
                        f"expected {(1000, expected_reason)!r}"
                    )
        finally:
            if child.returncode is None:
                child.kill()
                await child.wait()
    controls = "server-initiated Close 1000 with echoed reason" if peer_closes else "matching Pong and client-initiated Close 1000"
    print(f"verified WebSocket opening, UTF-8 text round trip, and {controls}", flush=True)


class ObservedDeflate(Extension):
    name = "permessage-deflate"

    def __init__(self, inner, incoming, outgoing):
        self.inner = inner
        self.incoming = incoming
        self.outgoing = outgoing

    def decode(self, frame, *, max_size=None):
        self.incoming.append((frame.opcode, frame.fin, frame.rsv1))
        return self.inner.decode(frame, max_size=max_size)

    def encode(self, frame):
        encoded = self.inner.encode(frame)
        self.outgoing.append((encoded.opcode, encoded.fin, encoded.rsv1))
        return encoded


class ObservedFactory(ServerPerMessageDeflateFactory):
    def __init__(self, incoming, outgoing, selected):
        super().__init__(server_no_context_takeover=True, client_no_context_takeover=True)
        self.incoming, self.outgoing, self.selected = incoming, outgoing, selected

    def process_request_params(self, params, accepted_extensions):
        response, extension = super().process_request_params(params, accepted_extensions)
        self.selected.append(response)
        return response, ObservedDeflate(extension, self.incoming, self.outgoing)


async def check_session(executable, peer_closes, ca_file=None, compressed=False):
    requests = []
    accepted = 0
    result = asyncio.get_running_loop().create_future()
    expected_reason = "catalog complete: 書架" if peer_closes else ""
    context = None
    names = []
    incoming, outgoing, selected = [], [], []
    extensions = [ObservedFactory(incoming, outgoing, selected)] if compressed else None
    if ca_file is not None:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(ca_file.with_name("server.pem"), ca_file.with_name("server.key"))
        context.set_alpn_protocols(["http/1.1"])
        context.set_servername_callback(lambda _, name, __: names.append(name))

    async def peer(connection):
        nonlocal accepted
        accepted += 1
        try:
            if context is not None:
                tls = connection.transport.get_extra_info("ssl_object")
                assert tls is not None and tls.version() in ("TLSv1.2", "TLSv1.3")
                assert tls.selected_alpn_protocol() is None
            await connection.send("welcome")
            requests.append(await connection.recv())
            assert requests[-1] == "書架 café"
            await connection.send("saved: " + requests[-1])
            requests.append(await connection.recv())
            assert requests[-1] == "second entry"
            data = "saved: 書架".encode()

            async def fragments():
                # Split a valid UTF-8 scalar across ordinary WebSocket fragments.
                yield data[:8]
                pong = await connection.ping(b"between")
                await asyncio.wait_for(pong, 1)
                yield data[8:]

            await connection.send(fragments(), text=True)
            requests.append(await connection.recv())
            assert requests[-1] == b"\x00\xffbooks"
            await connection.send(requests[-1])
            document = [part async for part in connection.recv_streaming()]
            assert len(document) == (1 if compressed else 2)
            assert "".join(document) == "a" * 65535 + "書" + "b" * 5000
            await connection.send("document received")
            attachment = [part async for part in connection.recv_streaming()]
            assert [len(part) for part in attachment] == ([131072] if compressed else [65536, 65536])
            assert b"".join(attachment) == b"\x00" + b"Z" * 131070 + b"\xff"
            await connection.send("attachment received")
            if peer_closes:
                await connection.close(code=1000, reason=expected_reason)
            else:
                await connection.wait_closed()
            result.set_result((connection.close_code, connection.close_reason))
        except Exception as error:
            if not result.done():
                result.set_exception(error)
            raise

    async with serve(peer, "127.0.0.1", 0, compression=None, ping_interval=None,
                     close_timeout=1, ssl=context, extensions=extensions) as listener:
        port = listener.sockets[0].getsockname()[1]
        mode = "owned-peer-close" if peer_closes else "owned-client-close"
        args = [mode]
        if ca_file is not None:
            args = [mode.replace("owned-", "owned-tls-"), str(ca_file)]
        if compressed:
            args[0] = args[0].replace("owned-", "owned-deflate-")
        child = await asyncio.create_subprocess_exec(executable, str(port), *args)
        try:
            async with asyncio.timeout(6):
                status = await child.wait()
                if status:
                    raise RuntimeError(f"owned session exited with status {status}")
                assert await result == (1000, expected_reason)
                assert accepted == 1 and requests == ["書架 café", "second entry", b"\x00\xffbooks"]
                if context is not None:
                    assert names == ["localhost"], names
                if compressed:
                    assert len(selected) == 1 and set(selected[0]) == {
                        ("server_no_context_takeover", None), ("client_no_context_takeover", None),
                    }, selected
                    assert any(opcode == Opcode.TEXT and fin and rsv1 for opcode, fin, rsv1 in incoming)
                    assert any(opcode == Opcode.BINARY and fin and rsv1 for opcode, fin, rsv1 in incoming)
                    assert (Opcode.TEXT, False, True) in outgoing
                    assert (Opcode.CONT, False, False) in outgoing
                    assert all(not rsv1 for opcode, _, rsv1 in incoming + outgoing
                               if opcode in (Opcode.CONT, Opcode.PING, Opcode.PONG, Opcode.CLOSE))

        finally:
            if child.returncode is None:
                child.kill()
                await child.wait()
            if result.done() and not result.cancelled():
                result.exception()  # Retrieve any peer exception on child failure.
    scheme = "wss" if context is not None else "ws"
    print(f"owned {scheme}{' deflate' if compressed else ''} session: greeting, incoming fragments + Pong, binary, outgoing document/attachment fragments, {mode} verified")


async def run_plain_peer(executable, mode, exchange):
    result = asyncio.get_running_loop().create_future()

    async def peer(connection):
        try:
            await exchange(connection)
        except Exception as exc:
            result.set_exception(exc)
        else:
            result.set_result(None)

    async with serve(
        peer, "127.0.0.1", 0, compression=None, ping_interval=None, close_timeout=1
    ) as listener:
        port = listener.sockets[0].getsockname()[1]
        child = await asyncio.create_subprocess_exec(executable, str(port), mode)
        try:
            async with asyncio.timeout(6):
                assert await child.wait() == 0
                await result
        finally:
            if child.returncode is None:
                child.kill()
                await child.wait()
            if result.done() and not result.cancelled():
                result.exception()


async def check_owned_ping(executable):
    async def exchange(connection):
        assert await connection.recv() == "start"
        # Flush the readiness signal, two whole messages and the first
        # fragment together, before the client can send its Ping.
        async with connection.send_context():
            connection.protocol.send_text(b"armed")
            connection.protocol.send_text(b"queued first")
            connection.protocol.send_text(b"queued second")
            connection.protocol.send_text(b"green ", fin=False)
        # This command is sent only after the client observes Pong.
        assert await connection.recv() == "finish"
        async with connection.send_context():
            connection.protocol.send_continuation(b"tea", fin=True)
        await connection.wait_closed()
        assert connection.close_code == 1000

    await run_plain_peer(executable, "owned-ping", exchange)
    print("owned Ping: FIFO messages and fragmented message preserved across Pong")


async def check_text_feed(executable):
    async def delivery(message, code, reason):
        async def exchange(connection):
            assert connection.request.path == "/notices"
            assert await connection.recv() == "subscribe books"
            await connection.send(message)
            if code == 1000:
                assert await connection.recv() == "shown"
            await connection.wait_closed()
            assert (connection.close_code, connection.close_reason) == (code, reason)

        await run_plain_peer(executable, "owned-text-feed", exchange)

    at_limit = "books: " + "書" * 5 + "ab"
    assert len(at_limit.encode("utf-8")) == 24
    await delivery(at_limit, 1000, "")
    await delivery(b"books: compact", 1003, "仅接收文本")  # UTF-8 bytes; binary opcode
    await delivery("music: recital", 1008, "订阅不匹配")
    await delivery(at_limit + "c", 1009, "通知超长")
    print("book notices: displayed exact-limit text; binary, topic, and size Close replies verified")


async def check_owned_protocol(executable, ca_file=None, compressed=False, multi=False,
                               authenticated=False):
    assert not authenticated or (ca_file is not None and (compressed != multi))
    token = "owned-wss-protocol.v2_~+/="
    openings = []
    protocol = "catalog.v1" if multi else "catalog.v2"
    offers = "catalog.v2, catalog.v1" if multi else protocol
    context = None
    names = []
    incoming, outgoing, selected = [], [], []
    extensions = [ObservedFactory(incoming, outgoing, selected)] if compressed else None
    count = 32 if compressed else 1
    if ca_file is not None:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(ca_file.with_name("server.pem"), ca_file.with_name("server.key"))
        context.set_servername_callback(lambda _, name, __: names.append(name))
    result = asyncio.get_running_loop().create_future()

    async def opening(_connection, request):
        expected = ["Bearer " + token] if authenticated else []
        assert request.headers.get_all("Authorization") == expected, (
            "unexpected synthetic authorization field count or value"
        )
        openings.append(request.path)

    async def peer(connection):
        try:
            assert connection.subprotocol == protocol
            assert connection.request.headers.get_all("Sec-WebSocket-Protocol") == [offers]
            if multi:
                assert connection.request.headers.get_all("Sec-WebSocket-Extensions") == []
            assert await connection.recv() == "list books" * count
            await connection.send(f"{protocol}: 2 books" * count)
            await connection.wait_closed()
            assert connection.close_code == 1000
        except Exception as exc:
            result.set_exception(exc)
        else:
            result.set_result(None)

    async with serve(peer, "127.0.0.1", 0, subprotocols=[protocol],
                     compression=None, extensions=extensions, ping_interval=None, close_timeout=1,
                     ssl=context, process_request=opening) as listener:
        port = listener.sockets[0].getsockname()[1]
        mode = "owned-protocol-deflate" if compressed else "owned-protocol"
        args = [mode] if ca_file is None else [mode + "-tls", str(ca_file)]
        if multi:
            args = ["owned-multi-tls", str(ca_file)]
        if authenticated and not multi:
            args = ["owned-auth-protocol-tls", str(ca_file)]
        env = {"PATH": os.defpath}
        if authenticated:
            env["SHANHAI_WS_BEARER"] = token
        child = await asyncio.create_subprocess_exec(
            executable, str(port), *args, env=env,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        try:
            async with asyncio.timeout(6):
                stdout, stderr = await child.communicate()
                assert child.returncode == 0 and not stdout and not stderr
                assert openings == ["/"]
                await result
                if compressed:
                    assert len(selected) == 1
                    assert set(selected[0]) == {
                        ("server_no_context_takeover", None),
                        ("client_no_context_takeover", None),
                    }
                    for frames in (incoming, outgoing):
                        assert [(fin, rsv1) for opcode, fin, rsv1 in frames
                                if opcode == Opcode.TEXT] == [(True, True)]
                        assert all(not rsv1 for opcode, _, rsv1 in frames
                                   if opcode == Opcode.CLOSE)
                if ca_file is not None:
                    assert names == ["localhost"]
        finally:
            if child.returncode is None:
                child.kill()
                await child.wait()
            if result.done() and not result.cancelled():
                result.exception()
    label = "authenticated " if authenticated else ""
    print(f"owned {label}{'wss' if ca_file else 'ws'} session: selected {protocol}, exact reply and close verified")


async def main(executable):
    await check(executable, peer_closes=False)
    await check(executable, peer_closes=True)
    await check_session(executable, peer_closes=False)
    await check_session(executable, peer_closes=True)
    await check_session(executable, peer_closes=False, compressed=True)
    await check_owned_ping(executable)
    await check_text_feed(executable)
    await check_owned_protocol(executable)
    await check_owned_protocol(executable, compressed=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-wss-proof-") as work:
        directory = Path(work)
        make_fixtures(directory)
        await check_owned_protocol(executable, ca_file=directory / "ca.pem")
        await check_owned_protocol(executable, ca_file=directory / "ca.pem", compressed=True)
        await check_owned_protocol(executable, ca_file=directory / "ca.pem", multi=True)
        await check_session(executable, peer_closes=False, ca_file=directory / "ca.pem")
        await check_session(executable, peer_closes=True, ca_file=directory / "ca.pem")
        await check_session(executable, peer_closes=True, ca_file=directory / "ca.pem", compressed=True)


async def close_metadata_only(executable):
    await check_session(executable, peer_closes=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-wss-close-metadata-") as work:
        directory = Path(work)
        make_fixtures(directory)
        await check_session(executable, peer_closes=True, ca_file=directory / "ca.pem")


async def authenticated_only(executable, *, application_close=False):
    token = "owned-wss-fixture.v1_~+/="
    complete = asyncio.get_running_loop().create_future()
    with tempfile.TemporaryDirectory(prefix="shanhai-wss-authenticated-") as work:
        directory = Path(work)
        make_fixtures(directory)
        ca_file = directory / "ca.pem"
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(directory / "server.pem", directory / "server.key")
        names, upgrades = [], []
        context.set_servername_callback(lambda _, name, __: names.append(name))

        async def opening(_connection, request):
            assert request.path == "/catalog"
            assert request.headers.get_all("Authorization") == ["Bearer " + token], (
                "expected one exact synthetic authorization field"
            )
            upgrades.append(request.path)

        async def peer(connection):
            try:
                assert connection.transport.get_extra_info("ssl_object") is not None
                assert await connection.recv() == "list books"
                await connection.send("catalog: 2 books")
                await connection.wait_closed()
                expected_close = (4001, "catalog complete: 書架") if application_close else (1000, "")
                assert (connection.close_code, connection.close_reason) == expected_close
                complete.set_result(None)
            except Exception as error:
                if not complete.done():
                    complete.set_exception(error)
                raise

        async with serve(peer, "127.0.0.1", 0, ssl=context, process_request=opening,
                         compression=None, ping_interval=None, close_timeout=1) as listener:
            port = listener.sockets[0].getsockname()[1]
            mode = "owned-app-close-tls" if application_close else "owned-auth-tls"
            child = await asyncio.create_subprocess_exec(
                executable, str(port), mode, str(ca_file),
                env={"PATH": os.defpath, "SHANHAI_WS_BEARER": token},
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            )
            try:
                async with asyncio.timeout(6):
                    stdout, stderr = await child.communicate()
                    assert child.returncode == 0 and not stdout and not stderr
                    await complete
                assert names == ["localhost"] and upgrades == ["/catalog"]
            finally:
                if child.returncode is None:
                    child.kill()
                    await child.wait()
                if complete.done() and not complete.cancelled():
                    complete.exception()
    print("Verified one authenticated WSS upgrade, exact catalog reply and " +
          ("client application Close 4001 with exact reason" if application_close else "normal Close 1000"))


async def authenticated_protocol_only(executable):
    await check_owned_protocol(executable)
    with tempfile.TemporaryDirectory(prefix="shanhai-wss-authenticated-protocol-") as work:
        directory = Path(work)
        make_fixtures(directory)
        ca_file = directory / "ca.pem"
        await check_owned_protocol(executable, ca_file=ca_file, compressed=True)
        await check_owned_protocol(executable, ca_file=ca_file, compressed=True,
                                   authenticated=True)


async def authenticated_multi_only(executable):
    with tempfile.TemporaryDirectory(prefix="shanhai-wss-multi-authenticated-") as work:
        directory = Path(work)
        make_fixtures(directory)
        ca_file = directory / "ca.pem"
        await check_owned_protocol(executable, ca_file=ca_file, multi=True)
        await check_owned_protocol(executable, ca_file=ca_file, multi=True, authenticated=True)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[2] == "--peer-close-only":
        asyncio.run(close_metadata_only(sys.argv[1]))
    elif len(sys.argv) == 3 and sys.argv[2] == "--text-feed-only":
        asyncio.run(check_text_feed(sys.argv[1]))
    elif len(sys.argv) == 3 and sys.argv[2] == "--application-close-only":
        asyncio.run(authenticated_only(sys.argv[1], application_close=True))
    elif len(sys.argv) == 3 and sys.argv[2] == "--authenticated-only":
        asyncio.run(authenticated_only(sys.argv[1]))
    elif len(sys.argv) == 3 and sys.argv[2] == "--authenticated-multi-only":
        asyncio.run(authenticated_multi_only(sys.argv[1]))
    elif len(sys.argv) == 3 and sys.argv[2] == "--authenticated-protocol-only":
        asyncio.run(authenticated_protocol_only(sys.argv[1]))
    else:
        asyncio.run(main(sys.argv[1]))
