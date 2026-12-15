///|
/// A valid trailer field can be inserted into the HPACK dynamic table even
/// though the application does not consume trailer metadata. The next stream
/// may reference that entry, here index 62, the newest dynamic entry.
test "fragmented request trailers close the original stream and update HPACK" {
  let conn = Http2Conn::new()
  conn.feed(flow_preface([]))
  conn.feed(flow_headers_open(1))
  conn.feed(flow_headers(3))
  guard conn.next() is Some(Headers(_)) else { fail("first request") }
  guard conn.next() is Some(Headers(_)) else { fail("second request") }
  let trailers = @buffer.Buffer()
  encode_frame(trailers, Headers, flag_end_stream(), 1, b"\x40\x07x-pa")
  encode_frame(trailers, Continuation, flag_end_headers(), 1, b"rts\x012")
  let wire = trailers.to_bytes()
  for i in 0..<(wire.length() - 1) {
    conn.feed(wire[i:i + 1])
    assert_true(conn.next() is None)
  }
  conn.feed(wire[wire.length() - 1:])
  guard conn.next() is Some(Data(stream_id=1, data~, end=true)) else {
    fail("missing end of first request")
  }
  assert_eq(data, b"")
  assert_eq(conn.last_stream_id(), 3)
  conn.finish_stream(1)
  let next = @buffer.Buffer()
  encode_frame(
    next,
    Headers,
    flag_end_stream() | flag_end_headers(),
    5,
    flow_request_headers() + b"\xbe",
  )
  conn.feed(next.to_bytes())
  guard conn.next() is Some(Headers(req)) else { fail("third request") }
  assert_eq(req.stream_id, 5)
  assert_eq(req.headers.length(), 1)
  assert_eq(req.headers[0].name, "x-parts")
  assert_eq(req.headers[0].value, "2")
}

///|
test "empty trailing HEADERS finish a request with no DATA" {
  let conn = Http2Conn::new()
  conn.feed(flow_preface([]))
  conn.feed(flow_headers_open(1))
  let wire = @buffer.Buffer()
  encode_frame(wire, Headers, flag_end_stream() | flag_end_headers(), 1, b"")
  conn.feed(wire.to_bytes())
  guard conn.next() is Some(Headers(_)) else { fail("missing request") }
  guard conn.next() is Some(Data(stream_id=1, data~, end=true)) else {
    fail("missing body end")
  }
  assert_eq(data, b"")
  conn.finish_stream(1)
  assert_eq(conn.send_credit(1), 0)
}
