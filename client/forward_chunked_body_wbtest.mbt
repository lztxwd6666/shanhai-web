///|
async test "fragmented chunk metadata and data decode once without consuming the suffix" {
  let parts = [
    b"\nbo", b"o\r", b"\n2\r\nk", b"s\r\n0\r", b"\nCatalog-Status: complete\r\n",
    b"\r\nnext",
  ]
  let mut offset = 0
  let mut within = 0
  let read : async (Int32) -> Bytes? = limit => {
    guard offset < parts.length() else { return None }
    let part = parts[offset]
    let end = part.length().min(within + limit)
    let fragment = part[within:end].to_owned()
    if end == part.length() {
      offset += 1
      within = 0
    } else {
      within = end
    }
    Some(fragment)
  }
  let (body, unread) = receive_forward_chunked_body(read, b"3\r"[:], 5)
  assert_eq(body, b"books")
  assert_eq(unread, b"next")
  assert_eq(offset, parts.length())
}

///|
async test "proxy chunked delivery requires the terminating zero chunk" {
  let stopped = try {
    ignore(receive_forward_chunked_body(_ => None, b"5\r\nbooks\r\n"[:], 5))
    false
  } catch {
    HttpForwardExchangeError::UnexpectedEof => true
    _ => false
  }
  assert_true(stopped)
}

///|
async test "chunk delivery starts before the rest of the wire chunk arrives" {
  let delivered = @buffer.Buffer()
  let read_count = Ref(0)
  let suffix = pump_forward_chunked_body(
    limit => {
      read_count.val += 1
      let reply = match read_count.val {
        1 => {
          assert_eq(delivered.to_bytes(), b"he")
          b"llo"
        }
        2 => b"\r\n"
        3 => b"0\r\n\r\nnext"
        _ => fail("unexpected response read")
      }
      assert_true(reply.length() <= limit)
      Some(reply)
    },
    b"5\r\nhe"[:],
    5,
    part => delivered.write_bytesview(part),
  )
  assert_eq(delivered.to_bytes(), b"hello")
  assert_eq(suffix, b"next")
  assert_eq(read_count.val, 3)
}

///|
async test "chunk pull yields bounded pieces and exact suffix after trailers" {
  let pull = ForwardChunkPull::new(
    _ => fail("fully buffered response must not read transport"),
    b"5\r\nhello\r\n0\r\nX-Note: done\r\n\r\nnext"[:],
    5,
  )
  for (limit, expected) in [(1, b"h"), (3, b"ell"), (3, b"o")] {
    assert_eq(pull.next(limit).map(part => part.to_owned()), Some(expected))
  }
  assert_true(pull.next(3) is None)
  assert_true(pull.next(3) is None)
  assert_eq(pull.pending.to_owned(), b"next")
}

///|
async test "chunk pull rejects invalid prefixes, bad terminators, and excess metadata" {
  for
    (pending, budget) in [
      (b"zz\r\n", 5),
      (b"5\r\nhelloXX", 5),
      (@utf8.encode("1;" + "a".repeat(70000) + "\r\nx\r\n0\r\n\r\n"), 0),
    ] {
    let rejected = try {
      ignore(receive_forward_chunked_body(_ => None, pending[:], budget))
      false
    } catch {
      HttpForwardExchangeError::Decode(
        HttpForwardResponseDecodeError::Delivery(InvalidFraming),
      ) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
async test "empty reset chunk terminator consumes only its framing" {
  let mut reads = 0
  let (body, unread) = receive_forward_chunked_body(
    _ => {
      reads += 1
      assert_eq(reads, 1)
      Some(b"\n\r\nnext")
    },
    b"0\r"[:],
    32,
    reset_content=true,
  )
  assert_eq(body, b"")
  assert_eq(unread, b"next")
  assert_eq(reads, 1)
}
