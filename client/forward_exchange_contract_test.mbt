///|
test "forward GET codecs compose with informational and final response heads" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  let request = @buffer.Buffer()
  let route = proxy.write_head(request, Get, "http://catalog.test/items")
  assert_eq(route.proxy_authority, "relay.test:3128")
  assert_eq(
    request.to_bytes(),
    b"GET http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n",
  )

  // A single input buffer may already include two heads and the final body.
  let wire = b"HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload; as=style\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"
  guard @http.parse_response_head(wire) is Complete(hints, next_offset) else {
    fail("expected complete informational head")
  }
  assert_eq(hints.status, 103)
  assert_eq(
    hints.headers.get("Link"),
    Some("</catalog.css>; rel=preload; as=style"),
  )
  guard @http.parse_response_head(wire[next_offset:])
    is Complete(response, head_size) else {
    fail("expected complete final head")
  }
  assert_eq(response.status, 200)
  assert_eq(
    @http.framing_of(response.headers, is_request=false),
    @http.Length(5L),
  )
  assert_eq(wire[next_offset + head_size:], b"hello")
}

///|
test "forward HEAD codec retains representation length without reading a body" {
  let proxy = HttpForwardProxy::parse("http://relay.test:3128")
  let request = @buffer.Buffer()
  let route = proxy.write_head(request, Head, "http://catalog.test/items")
  assert_eq(route.proxy_authority, "relay.test:3128")
  assert_eq(
    request.to_bytes(),
    b"HEAD http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n",
  )

  let wire = b"HTTP/1.1 200 OK\r\nContent-Length: 42\r\n\r\n"
  guard @http.parse_response_head(wire) is Complete(head, consumed) else {
    fail("expected complete HEAD response")
  }
  assert_eq(head.headers.get("Content-Length"), Some("42"))
  assert_eq(consumed, wire.length())
}

///|
test "forward GET accumulates short prefixes and delivers only the fixed body" {
  let wire = b"HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhelloHTTP/1.1 204 No Content\r\n\r\n"
  let suffix = b"HTTP/1.1 204 No Content\r\n\r\n"
  let end = wire.length() - suffix.length()
  for size in 0..<end {
    assert_true(
      scripted_http_forward_response(Get, wire[:size], max_body_bytes=5L)
      is None,
    )
  }
  for size in [end, wire.length()] {
    let prefix = wire[:size]
    guard scripted_http_forward_response(Get, prefix, max_body_bytes=5L)
      is Some((head, body, consumed)) else {
      fail("expected a complete forward GET response")
    }
    assert_eq(head.status, 200)
    assert_eq(body, b"hello")
    assert_eq(consumed, end)
    assert_eq(prefix[consumed:], wire[end:size])
  }
  assert_eq(wire[end:], suffix)
}

///|
/// Test-only decoder script: replay an accumulated prefix, retaining it all
/// until there is a final bodyless or fixed-length response. Connection-level
/// deadlines, EOF reporting, and interim-head budgets belong to a transport.
fn scripted_http_forward_response(
  read_verb : HttpForwardReadMethod,
  prefix : BytesView,
  max_body_bytes~ : Int64,
) -> (@http.ResponseHead, BytesView, Int32)? raise Error {
  let mut offset = 0
  while offset < prefix.length() {
    guard @http.parse_response_head(prefix[offset:])
      is Complete(head, head_size) else {
      return None
    }
    offset += head_size
    match plan_http_forward_response(read_verb, head, max_body_bytes~) {
      AwaitFinal => ()
      NoBody => return Some((head, prefix[offset:offset], offset))
      FixedLength(length) => {
        guard length <= (prefix.length() - offset).to_int64() else {
          return None
        }
        let consumed = offset + length.to_int()
        return Some((head, prefix[offset:consumed], consumed))
      }
    }
  }
  None
}
