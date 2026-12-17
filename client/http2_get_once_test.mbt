///|
async test "one-shot HTTP/2 GET reads partial bytes and stops at the final DATA" {
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.server_settings_frame())
  out.write_bytesview(@http2.settings_ack_frame())
  out.write_bytesview(@http2.encode_headers(1, 103, [], end_stream=false))
  out.write_bytesview(
    @http2.encode_response(
      1,
      200,
      [@http2.Field::{ name: "content-length", value: "5", }],
      b"books",
      max_frame_size=16384,
    ),
  )
  let response = out.to_bytes()
  let input = response + @http2.settings_ack_frame()
  let writes = []
  let mut received = 0
  let result = http2_get_once(
    Url::parse("http://catalog.example/books?sort=title"),
    write=bytes => writes.push(bytes),
    read=limit => {
      let stop = received + (if limit < 3 { limit } else { 3 })
      guard stop <= input.length() else { return None }
      let chunk = input[received:stop].to_owned()
      received = stop
      Some(chunk)
    },
    max_body_bytes=5,
    timeout_ms=1000,
  )
  assert_eq(received, response.length())
  assert_eq(writes.length(), 3)
  assert_eq(writes[0], @http2.client_start_bytes())
  assert_eq(writes[1], @http2.settings_ack_frame())
  let server = @http2.Http2Conn::new()
  server.feed(writes[0])
  server.feed(writes[1])
  server.feed(writes[2])
  assert_true(server.next() is Some(@http2.Event::SettingsAck))
  guard server.next() is Some(@http2.Event::Headers(req)) else {
    fail("expected catalog GET")
  }
  assert_eq(req.verb, "GET")
  assert_eq(req.authority, Some("catalog.example"))
  assert_eq(req.target, "/books?sort=title")
  assert_eq(result.head.status, 200)
  assert_eq(result.body, b"books")
}

///|
async test "one-shot HTTP/2 GET rejects HTTPS before invoking callbacks" {
  let mut calls = 0
  let refused = try {
    ignore(
      http2_get_once(
        Url::parse("https://catalog.example/books"),
        write=_ => calls += 1,
        read=_ => {
          calls += 1
          None
        },
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    Http2GetOnceError::InvalidOrigin => true
    _ => false
  }
  assert_true(refused)
  assert_eq(calls, 0)
}

///|
async test "one-shot HTTP/2 cooperative deadline covers the receive callback" {
  let mut writes = 0
  let timed_out = try {
    ignore(
      http2_get_once(
        Url::parse("http://catalog.example/books"),
        write=_ => writes += 1,
        read=_ => {
          @async.sleep(1000)
          None
        },
        max_body_bytes=5,
        timeout_ms=20,
      ),
    )
    false
  } catch {
    Http2GetOnceError::Timeout => true
    _ => false
  }
  assert_true(timed_out)
  assert_eq(writes, 1)
}
