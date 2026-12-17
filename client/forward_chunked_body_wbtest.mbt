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
