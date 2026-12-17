///|
async test "opt-in forward GET reads a legacy close-delimited catalog through EOF" {
  let proxy = HttpForwardProxy::parse("http://relay.example:3128")
  let chunks = [
    b"HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\nbo", b"oks",
  ]
  let mut reads = 0
  let result = proxy.exchange_once_with_eof_body(
    Get,
    "http://catalog.example/books",
    write=(route, bytes) => {
      assert_eq(route.proxy_authority, "relay.example:3128")
      assert_true(
        @utf8.decode_lossy(bytes).has_prefix(
          "GET http://catalog.example/books HTTP/1.1",
        ),
      )
    },
    read=limit => {
      let i = reads
      reads += 1
      if i < chunks.length() {
        assert_true(chunks[i].length() <= limit)
        Some(chunks[i])
      } else {
        assert_eq(limit, 1)
        None
      }
    },
    max_body_bytes=5,
    timeout_ms=1000,
  )
  assert_eq(result.head.status, 200)
  assert_eq(result.body, b"books")
  assert_eq(result.unread, b"")
  assert_eq(reads, 3)
}

///|
async test "opt-in close-delimited GET refuses an ordinary body above its byte cap" {
  let proxy = HttpForwardProxy::parse("http://relay.example:3128")
  let chunks = [b"HTTP/1.0 200 OK\r\n\r\nbook", b"s"]
  let mut reads = 0
  let stopped = try {
    ignore(
      proxy.exchange_once_with_eof_body(
        Get,
        "http://catalog.example/books",
        write=(_, _) => (),
        read=limit => {
          let chunk = chunks[reads]
          reads += 1
          assert_true(chunk.length() <= limit)
          Some(chunk)
        },
        max_body_bytes=4,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    HttpForwardExchangeError::EofBodyLimit(4) => true
    _ => false
  }
  assert_true(stopped)
  assert_eq(reads, 2)
}
