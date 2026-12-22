"""Verify the fixed MoonBit probe against an installed Python websockets peer."""

import asyncio
import sys

from websockets.asyncio.server import serve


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


async def check_session(executable, peer_closes):
    requests = []
    accepted = 0
    result = asyncio.get_running_loop().create_future()
    expected_reason = "catalog complete" if peer_closes else ""

    async def peer(connection):
        nonlocal accepted
        accepted += 1
        try:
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
                     close_timeout=1) as listener:
        port = listener.sockets[0].getsockname()[1]
        mode = "owned-peer-close" if peer_closes else "owned-client-close"
        child = await asyncio.create_subprocess_exec(executable, str(port), mode)
        try:
            async with asyncio.timeout(6):
                status = await child.wait()
                if status:
                    raise RuntimeError(f"owned session exited with status {status}")
                assert await result == (1000, expected_reason)
                assert accepted == 1 and requests == ["書架 café", "second entry", b"\x00\xffbooks"]
        finally:
            if child.returncode is None:
                child.kill()
                await child.wait()
            if result.done() and not result.cancelled():
                result.exception()  # Retrieve any peer exception on child failure.
    print(f"owned WebSocket session: greeting, UTF-8 fragments + Pong, binary, {mode} verified")


async def main(executable):
    await check(executable, peer_closes=False)
    await check(executable, peer_closes=True)
    await check_session(executable, peer_closes=False)
    await check_session(executable, peer_closes=True)


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1]))
