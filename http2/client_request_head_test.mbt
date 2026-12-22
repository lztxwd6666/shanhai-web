///|
test "client request head encodes ordinary GET, HEAD, and OPTIONS with no body" {
  for verb in [@http.Get, @http.Head, @http.Options] {
    let req = @http.Request::new(
      verb~,
      target="/catalog?sort=title",
      version=@http.Http11,
      headers=@http.Headers::from_array([("Accept", " text/plain ")]),
      body=b"",
    )
    let wire = encode_client_request_head(
      1,
      req,
      scheme="https",
      authority="books.example:8443",
    )
    let header = decode_frame_header(wire[:])
    assert_true(header.kind is Headers)
    assert_eq(header.flags, flag_end_headers() | flag_end_stream())
    let conn = Http2Conn::new()
    conn.feed(client_start_bytes())
    conn.feed(wire)
    guard conn.next() is Some(Event::Headers(head)) else {
      fail("expected request head")
    }
    assert_eq(head.verb, verb.text())
    assert_eq(head.target, "/catalog?sort=title")
    assert_eq(head.headers.map(f => (f.name, f.value)), [
      ("accept", "text/plain"),
    ])
    assert_eq(head.authority, Some("books.example:8443"))
    assert_eq(head.scheme, "https")
    assert_false(head.has_body)
  }
}

///|
test "buffered client PUT carries exact method and representation metadata" {
  let body = b"{\"title\":\"Atlas 2\"}"
  let req = @http.Request::new(
    verb=@http.Put,
    target="/catalog/7",
    version=@http.Http11,
    headers=@http.Headers::from_array([
      ("Content-Type", "application/json"),
      ("Content-Length", body.length().to_string()),
    ]),
    body~,
  )
  let wire = encode_client_request_head(
    1,
    req,
    scheme="https",
    authority="books.example",
  )
  let header = decode_frame_header(wire[:])
  assert_true(header.kind is Headers)
  assert_eq(header.flags, flag_end_headers())
  let conn = Http2Conn::new()
  conn.feed(client_start_bytes())
  conn.feed(wire)
  guard conn.next() is Some(Event::Headers(head)) else {
    fail("expected request head")
  }
  assert_eq(head.verb, "PUT")
  assert_eq(head.target, "/catalog/7")
  assert_eq(head.headers.map(f => (f.name, f.value)), [
    ("content-type", "application/json"),
    ("content-length", body.length().to_string()),
  ])
  assert_true(head.has_body)
}
