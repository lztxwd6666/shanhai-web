///|
async test "callback forward GET writes the proxy route and reads exactly one body" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  let chunks = [
    b"HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload\r\n\r\nHTTP/1.1 200 OK\r\n",
    b"Content-Length: 5\r\n\r\nhe", b"llo",
  ]
  let mut writes = 0
  let mut reads = 0
  let result = proxy.exchange_once(
    Get,
    "http://catalog.test/items",
    write=(route, request) => {
      writes += 1
      assert_eq(route.proxy_authority, "relay.test:3128")
      assert_eq(
        request, b"GET http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n",
      )
    },
    read=limit => {
      guard reads < chunks.length() else { fail("read past the final body") }
      let chunk = chunks[reads]
      if reads == 2 {
        assert_eq(limit, 3)
      }
      assert_true(chunk.length() <= limit)
      reads += 1
      Some(chunk)
    },
    max_body_bytes=5,
    timeout_ms=1000,
  )
  assert_eq(writes, 1)
  assert_eq(reads, chunks.length())
  assert_eq(result.head.status, 200)
  assert_eq(result.body, b"hello")
  assert_eq(result.unread, b"")
}

///|
async test "callback forward HEAD leaves coalesced bytes with the caller" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  let mut reads = 0
  let result = proxy.exchange_once(
    Head,
    "http://catalog.test/items",
    write=(_, request) => {
      assert_eq(
        request, b"HEAD http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n",
      )
    },
    read=_ => {
      reads += 1
      guard reads == 1 else { fail("read a HEAD response body") }
      Some(
        b"HTTP/1.1 200 OK\r\nContent-Length: 42\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n",
      )
    },
    max_body_bytes=0,
    timeout_ms=1000,
  )
  assert_eq(reads, 1)
  assert_eq(result.head.headers.get("Content-Length"), Some("42"))
  assert_eq(result.body, b"")
  assert_eq(result.unread, b"HTTP/1.1 204 No Content\r\n\r\n")
}

///|
async test "callback forward exchange reports EOF before the declared body without retry" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  let mut writes = 0
  let mut reads = 0
  let eof = try {
    ignore(
      proxy.exchange_once(
        Get,
        "http://catalog.test/items",
        write=(_, _) => writes += 1,
        read=_ => {
          reads += 1
          if reads == 1 {
            Some(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhe")
          } else {
            None
          }
        },
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    HttpForwardExchangeError::UnexpectedEof => true
    _ => false
  }
  assert_true(eof)
  assert_eq(writes, 1)
  assert_eq(reads, 2)
}

///|
async test "one callback forward deadline covers both a pending write and read" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  for wait_in_write in [true, false] {
    let queued : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
    let mut writes = 0
    let mut reads = 0
    let timed_out = try {
      ignore(
        proxy.exchange_once(
          Get,
          "http://catalog.test/items",
          write=async fn(_, _) {
            writes += 1
            if wait_in_write {
              queued.get()
            }
          },
          read=async fn(_) {
            reads += 1
            queued.get()
            None
          },
          max_body_bytes=5,
          timeout_ms=20,
        ),
      )
      false
    } catch {
      HttpForwardExchangeError::Timeout => true
      _ => false
    }
    assert_true(timed_out)
    assert_eq(writes, 1)
    assert_eq(reads, if wait_in_write { 0 } else { 1 })
  }
}
