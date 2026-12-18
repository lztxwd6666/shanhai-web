"""Verify the fixed MoonBit probe against an installed Python websockets peer."""

import asyncio
import sys

from websockets.asyncio.server import serve


async def check(executable):
    peer_result = asyncio.get_running_loop().create_future()

    async def peer(connection):
        await connection.wait_closed()
        peer_result.set_result(connection.close_code)

    async with serve(
        peer, "127.0.0.1", 0, compression=None, ping_interval=None, close_timeout=1
    ) as listener:
        port = listener.sockets[0].getsockname()[1]
        child = await asyncio.create_subprocess_exec(executable, str(port))
        try:
            async with asyncio.timeout(6):
                status = await child.wait()
                if status:
                    raise RuntimeError(f"probe exited with status {status}")
                code = await peer_result
                if code != 1000:
                    raise RuntimeError(f"peer recorded close code {code}, expected 1000")
        finally:
            if child.returncode is None:
                child.kill()
                await child.wait()
    print("verified WebSocket opening, matching Pong, and normal Close 1000")


if __name__ == "__main__":
    asyncio.run(check(sys.argv[1]))
