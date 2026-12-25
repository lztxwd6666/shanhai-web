///|
let peer : String =
  #|import asyncio
  #|import sys
  #|from websockets.asyncio.client import connect
  #|
  #|async def main():
  #|    async with connect(
  #|        "ws://" + sys.argv[1] + "/catalog", subprotocols=["catalog.v2", "catalog.v1"],
  #|        compression=None, proxy=None, open_timeout=2, close_timeout=2,
  #|    ) as client:
  #|        assert client.subprotocol == "catalog.v1"
  #|        assert client.response.headers.get_all("Sec-WebSocket-Protocol") == ["catalog.v1"]
  #|        await client.send("stock books")
  #|        assert await client.recv() == "catalog.v1: 2 books"
  #|        await client.close(code=1000)
  #|        assert client.close_code == 1000
  #|
  #|asyncio.run(main())
  #|print("verified server-selected catalog.v1, exact stock exchange and normal close")

///|
/// A standard-library peer checks exact bytes after server-initiated close.
/// Unlike higher-level libraries it reads through TCP EOF after replying,
/// so a spurious second server Close cannot disappear in the client parser.
let close_peer : String =
  #|import base64
  #|import hashlib
  #|import os
  #|import select
  #|import socket
  #|import sys
  #|import time
  #|
  #|host, port = sys.argv[1].rsplit(":", 1)
  #|key = base64.b64encode(os.urandom(16))
  #|expected_accept = base64.b64encode(hashlib.sha1(
  #|    key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
  #|
  #|def read_exact(reader, size):
  #|    result = reader.read(size)
  #|    assert len(result) == size, result
  #|    return result
  #|
  #|def read_frame(reader, opcode, fin=True):
  #|    head = read_exact(reader, 2)
  #|    assert head[0] == ((0x80 if fin else 0) | opcode), head
  #|    assert not head[1] & 0x80, head  # server frames are unmasked
  #|    size = head[1]
  #|    if size == 126:
  #|        size = int.from_bytes(read_exact(reader, 2), "big")
  #|    elif size == 127:
  #|        size = int.from_bytes(read_exact(reader, 8), "big")
  #|    assert size <= 64 * 1024, ("server frame above 64 KiB", size)
  #|    return read_exact(reader, size)
  #|
  #|def send_frame(sock, opcode, payload, fin=True):
  #|    size = len(payload)
  #|    assert size <= 64 * 1024
  #|    mask = os.urandom(4)
  #|    masked = bytes(value ^ mask[i % 4] for i, value in enumerate(payload))
  #|    if size < 126:
  #|        length = bytes([0x80 | size])
  #|    elif size <= 65535:
  #|        length = bytes([0x80 | 126]) + size.to_bytes(2, "big")
  #|    else:
  #|        length = bytes([0x80 | 127]) + size.to_bytes(8, "big")
  #|    sock.sendall(bytes([(0x80 if fin else 0) | opcode]) + length + mask + masked)
  #|
  #|with socket.create_connection((host, int(port)), timeout=4) as sock:
  #|    with sock.makefile("rb") as reader:
  #|        sock.sendall(
  #|            b"GET /catalog HTTP/1.1\r\nHost: " + sys.argv[1].encode() +
  #|            b"\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
  #|            b"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: " + key +
  #|            b"\r\nSec-WebSocket-Protocol: catalog.v2, catalog.v1\r\n\r\n")
  #|        status = reader.readline()
  #|        assert status.startswith(b"HTTP/1.1 101 "), status
  #|        fields = {}
  #|        for line in iter(reader.readline, b"\r\n"):
  #|            assert line, "EOF before opening completed"
  #|            name, value = line.rstrip(b"\r\n").split(b":", 1)
  #|            fields.setdefault(name.lower(), []).append(value.strip())
  #|        assert fields[b"upgrade"] == [b"websocket"], fields
  #|        assert fields[b"connection"][0].lower() == b"upgrade", fields
  #|        assert fields[b"sec-websocket-accept"] == [expected_accept], fields
  #|        assert fields[b"sec-websocket-protocol"] == [b"catalog.v1"], fields
  #|        if sys.argv[2] == "delayed-pong":
  #|            ping = read_frame(reader, 9)
  #|            assert len(ping) == 4, ping
  #|            # The documented 2 x 300ms grace accepts an ordinary 450ms reply.
  #|            time.sleep(0.45)
  #|            send_frame(sock, 10, ping)
  #|        if sys.argv[2] == "fragmented-echo":
  #|            first = bytes(range(256)) * 256
  #|            tail = b"\x00catalog"
  #|            send_frame(sock, 2, first, fin=False)
  #|            send_frame(sock, 0, tail)
  #|            assert read_frame(reader, 2, fin=False) == first
  #|            assert read_frame(reader, 0) == tail
  #|        else:
  #|            send_frame(sock, 1, b"stock books")
  #|            assert read_frame(reader, 1) == b"catalog.v1: 2 books"
  #|        close = read_frame(reader, 8)
  #|        assert close == bytes([3, 232]), close
  #|        mode = sys.argv[2]
  #|        if mode == "handler-return":
  #|            assert not select.select([sock], [], [], 0.2)[0], "default handler closed before peer reply"
  #|        if mode == "handler-return-no-reply":
  #|            started = time.monotonic()
  #|            tail = reader.read(1)
  #|            elapsed = time.monotonic() - started
  #|            assert tail == b"", ("unexpected frame after Close", tail)
  #|            assert 0.5 <= elapsed < 2.5, ("unbounded or premature handler exit", elapsed)
  #|        else:
  #|            replied = time.monotonic()
  #|            send_frame(sock, 8, close)
  #|            tail = reader.read(1)
  #|            assert tail == b"", ("second server frame after Close", tail)
  #|            if mode == "handler-return":
  #|                assert time.monotonic() - replied < 0.65, "handler ignored valid peer Close until deadline"
  #|if sys.argv[2] == "delayed-pong":
  #|    print("wire: matching Pong after one interval, exact catalog receipt and normal close")
  #|if sys.argv[2] == "fragmented-echo":
  #|    print("wire: exact 65544-byte binary attachment echoed in two bounded frames")
  #|if sys.argv[2] == "handler-return-no-reply":
  #|    print("wire: one server Close 1000, bounded wait with no peer reply, TCP EOF")
  #|else:
  #|    print("wire: receipt, one server Close 1000, one masked peer Close, TCP EOF")

///|
async fn main {
  let args = @env.args()
  let attachment = args.length() == 2 && args[1] == "--fragmented-echo"
  let delayed_pong = args.length() == 2 && args[1] == "--delayed-pong"
  let returned = args.length() == 2 &&
    (args[1] == "--handler-return" || args[1] == "--handler-return-no-reply")
  let no_reply = returned && args[1] == "--handler-return-no-reply"
  let server_close = attachment ||
    delayed_pong ||
    returned ||
    (args.length() == 2 && args[1] == "--server-close")
  let close_reply_received = Ref(false)
  let returned_conn : Ref[@ws.Conn?] = Ref(None)
  let app = @web.App::new().try_get("/catalog", req => {
    let key = @ws.validate(req) catch {
      _ => return @web.Response::text("upgrade required").status(400)
    }
    @ws.accept_with_protocols(req, key, supported=["catalog.v1"], async fn(
      conn,
      selected,
    ) {
      assert_eq(selected, Some("catalog.v1"))
      if delayed_pong {
        @async.with_task_group(group => {
          group.spawn_bg(no_wait=true, () => conn.keepalive(interval_ms=300))
          guard conn.recv() is Some(message) else {
            fail("expected catalog after Pong")
          }
          assert_eq(message.text(), Some("stock books"))
          assert_eq(conn.state(), @ws.Open)
          conn.send_text("catalog.v1: 2 books")
          conn.close()
          assert_true(conn.recv() is None)
          close_reply_received.val = true
        })
        return
      }
      if conn.recv() is Some(message) {
        if attachment {
          assert_eq(message.opcode, @ws.Binary)
          assert_eq(message.payload.length(), 64 * 1024 + 8)
          assert_eq(conn.try_send_binary(message.payload[:]), @ws.Sent)
        } else {
          assert_eq(message.text(), Some("stock books"))
          conn.send_text("catalog.v1: 2 books")
        }
        if returned {
          // The default takeover finalizer, not this callback, owns closing.
          returned_conn.val = Some(conn)
        } else if server_close {
          conn.close()
          assert_true(conn.recv() is None)
          close_reply_received.val = true
        } else {
          ignore(conn.recv())
        }
      }
    })
  })
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(7000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      let result = @process.run(
        "python3",
        [
          "-I",
          "-B",
          "-c",
          if server_close {
            close_peer
          } else {
            peer
          },
          address,
          if delayed_pong {
            "delayed-pong"
          } else if attachment {
            "fragmented-echo"
          } else if returned {
            if no_reply {
              "handler-return-no-reply"
            } else {
              "handler-return"
            }
          } else {
            "normal-close"
          },
        ],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(result.exit_code, 0)
      if returned {
        guard returned_conn.val is Some(conn) else {
          fail("handler did not return a session")
        }
        assert_eq(conn.state(), @ws.Closed)
        println(
          "verified default handler finalization and terminal connection state",
        )
      } else if server_close {
        assert_true(close_reply_received.val)
        println(
          "verified final receipt, one server Close 1000, peer Close reply and transport EOF",
        )
      }
    })
  })
}
