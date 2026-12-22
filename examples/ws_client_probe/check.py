"""Verify the fixed MoonBit probe against an installed Python websockets peer."""

import asyncio
from pathlib import Path
import ssl
import sys
import tempfile

from websockets.asyncio.server import serve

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


async def check_session(executable, peer_closes, ca_file=None):
    requests = []
    accepted = 0
    result = asyncio.get_running_loop().create_future()
    expected_reason = "catalog complete" if peer_closes else ""
    context = None
    names = []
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
            assert len(document) == 2 and "".join(document) == "a" * 65535 + "書" + "b" * 5000
            await connection.send("document received")
            attachment = [part async for part in connection.recv_streaming()]
            assert [len(part) for part in attachment] == [65536, 65536]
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
                     close_timeout=1, ssl=context) as listener:
        port = listener.sockets[0].getsockname()[1]
        mode = "owned-peer-close" if peer_closes else "owned-client-close"
        args = [mode]
        if ca_file is not None:
            args = [mode.replace("owned-", "owned-tls-"), str(ca_file)]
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
        finally:
            if child.returncode is None:
                child.kill()
                await child.wait()
            if result.done() and not result.cancelled():
                result.exception()  # Retrieve any peer exception on child failure.
    scheme = "wss" if context is not None else "ws"
    print(f"owned {scheme} session: greeting, incoming fragments + Pong, binary, outgoing document/attachment fragments, {mode} verified")


async def main(executable):
    await check(executable, peer_closes=False)
    await check(executable, peer_closes=True)
    await check_session(executable, peer_closes=False)
    await check_session(executable, peer_closes=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-wss-proof-") as work:
        directory = Path(work)
        make_fixtures(directory)
        await check_session(executable, peer_closes=False, ca_file=directory / "ca.pem")
        await check_session(executable, peer_closes=True, ca_file=directory / "ca.pem")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1]))
