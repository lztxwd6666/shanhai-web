///|
async test "WebSocket opening exchange preserves coalesced first message bytes" {
  let mut chunks : Array[Bytes] = []
  let mut writes = 0
  let mut reads = 0
  let read : async (Int32) -> Bytes? = limit => {
    guard reads < chunks.length() else { fail("unexpected additional read") }
    let chunk = chunks[reads]
    reads += 1
    assert_true(chunk.length() <= limit)
    Some(chunk)
  }
  let upgrade = exchange_client_opening(
    authority="catalog.example:8080",
    target="/events/books",
    timeout_ms=1000,
    write=wire => {
      writes += 1
      guard @http.parse_head(wire[:], limits=@http.default_limits)
        is Complete(req, _) else {
        fail("expected opening request")
      }
      assert_eq(req.target(), "/events/books")
      let input = @web.Request::new(req, [])
      let response = upgrade_response(input, validate(input))
      let out = @buffer.Buffer()
      @http.encode_response(out, response.inner(), Http11, Get)
      let head = out.to_bytes()
      chunks = [
        head[:12].to_owned(),
        head[12:].to_owned() + b"\x81\x05books\x81\x05caf\xc3",
        b"\xa9\x81\x04maps",
      ]
    },
    read~,
  )
  assert_eq(writes, 1)
  assert_eq(reads, 2)
  assert_eq(upgrade.head.status, 101)
  assert_eq(upgrade.unread, b"\x81\x05books\x81\x05caf\xc3")
  guard decode_client_text(upgrade.unread[:]) is Some((first, used)) else {
    fail("expected first complete frame")
  }
  assert_eq(first, "books")
  let suffix = upgrade.unread[used:]
  assert_eq(decode_client_text(suffix), None)
  assert_eq(reads, 2)
  let more = read(128).unwrap()
  let pending = suffix.to_owned() + more
  guard decode_client_text(pending[:]) is Some((second, used)) else {
    fail("expected completed second frame")
  }
  assert_eq(second, "café")
  assert_eq(decode_client_text(pending[used:]), Some(("maps", 6)))
  assert_eq(reads, 3)
}

///|
async test "WebSocket opening exchange returns the ordinary HTTP refusal" {
  let mut writes = 0
  let mut reads = 0
  let refused = try {
    ignore(
      exchange_client_opening(
        authority="catalog.example",
        target="/books",
        timeout_ms=1000,
        write=_ => writes += 1,
        read=_ => {
          reads += 1
          Some(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nbooks")
        },
      ),
    )
    false
  } catch {
    ClientOpeningExchangeError::Handshake(ClientHandshakeError::HttpStatus(200)) =>
      true
    _ => false
  }
  assert_true(refused)
  assert_eq(writes, 1)
  assert_eq(reads, 1)
}

///|
async test "WebSocket opening exchange bounds a waiting read by its deadline" {
  let mut writes = 0
  let timed_out = try {
    ignore(
      exchange_client_opening(
        authority="catalog.example",
        target="/books",
        timeout_ms=20,
        write=_ => writes += 1,
        read=_ => {
          @async.sleep(1000)
          None
        },
      ),
    )
    false
  } catch {
    ClientOpeningExchangeError::Timeout => true
    _ => false
  }
  assert_true(timed_out)
  assert_eq(writes, 1)
}
