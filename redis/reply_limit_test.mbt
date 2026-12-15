///|
/// An ordinary five-byte value occupies eleven bytes including RESP framing.
/// The limit is per reply, not a cumulative budget for the connection.
async test "an exact-limit reply and a subsequent reply both succeed" {
  with_listener(async fn(server, port) {
    let conn = Conn::connect(port~, max_reply_bytes=11)
    defer conn.close()
    let peer = server.accept()
    defer peer.close()
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let expected = b"*2\r\n$3\r\nGET\r\n$1\r\nk\r\n"
        assert_eq(peer.read_exactly(expected.length()), expected)
        peer.write(b"$5\r\nhe")
        @async.pause()
        peer.write(b"llo\r\n")
        expect_ping(peer)
        peer.write(b"+PONG\r\n")
      })
      assert_eq(get(conn, "k"), Some("hello"))
      assert_true(ping(conn))
    })
  })
}

///|
async test "a reply above the configured pool limit closes the connection" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, max_size=1, max_reply_bytes=10)
    defer pool.close()
    let conn = pool.acquire()
    let peer = server.accept()
    defer peer.close()
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let expected = b"*2\r\n$3\r\nGET\r\n$1\r\nk\r\n"
        assert_eq(peer.read_exactly(expected.length()), expected)
        peer.write(b"$5\r\nhello\r\n")
      })
      let rejected = try {
        ignore(get(conn, "k"))
        false
      } catch {
        RedisError::Protocol(message) => message.contains("max_reply_bytes")
        _ => false
      }
      assert_true(rejected)
    })
    assert_true(conn.closed)
    pool.release(conn)
    assert_eq(pool.live, 0)
    assert_eq(pool.idle.length(), 0)
  })
}

///|
async test "a split reply must fit the cap across all its chunks" {
  with_listener(async fn(server, port) {
    let conn = Conn::connect(port~, max_reply_bytes=6)
    defer conn.close()
    let peer = server.accept()
    defer peer.close()
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        expect_ping(peer)
        peer.write(b"+PO")
        @async.pause()
        peer.write(b"NG\r\n")
      })
      let rejected = try {
        ignore(ping(conn))
        false
      } catch {
        RedisError::Protocol(_) => true
        _ => false
      }
      assert_true(rejected)
    })
    assert_true(conn.closed)
  })
}

///|
async test "reply byte limits must be positive" {
  for max_reply_bytes in [0, -1] {
    let rejected = try {
      ignore(Conn::connect(max_reply_bytes~))
      false
    } catch {
      RedisError::Connect(message) => message.contains("max_reply_bytes")
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "all prefixes of a bounded nested reply remain incomplete until the last byte" {
  let wire = b"*2\r\n$5\r\nhello\r\n*1\r\n:1\r\n"
  for i in 0..<wire.length() {
    assert_true(decode(wire[:i]) is Decoded::Incomplete)
  }
  guard decode(wire) is Decoded::Reply(reply, used) else {
    fail("expected reply")
  }
  assert_eq(used, wire.length())
  assert_eq(
    reply,
    Reply::Array([Reply::Bulk(b"hello"), Reply::Array([Reply::Integer(1L)])]),
  )
}

///|
async test "a fragmented bulk value exactly at the byte limit leaves the socket usable" {
  let header = b"$131072\r\n"
  let payload = Bytes::make(131072, b'x')
  let cap = header.length() + payload.length() + 2
  with_listener(async fn(server, port) {
    let conn = Conn::connect(port~, max_reply_bytes=cap)
    defer conn.close()
    let peer = server.accept()
    defer peer.close()
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let expected = b"*2\r\n$3\r\nGET\r\n$1\r\nk\r\n"
        assert_eq(peer.read_exactly(expected.length()), expected)
        peer.write(header)
        @async.pause()
        peer.write(payload)
        @async.pause()
        peer.write(b"\r\n")
        expect_ping(peer)
        peer.write(b"+PONG\r\n")
      })
      guard conn.call(Command::new(["GET", "k"])) is Reply::Bulk(body) else {
        fail("expected bulk")
      }
      assert_true(body == payload)
      assert_true(ping(conn))
    })
  })
}
