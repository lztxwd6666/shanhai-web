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


async def main(executable):
    await check(executable, peer_closes=False)
    await check(executable, peer_closes=True)


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1]))
