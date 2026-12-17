///|
async test "HTTPS2 HEAD writes a bodyless request and retains the representation length" {
  let request = Request::new(
    verb="HEAD",
    url="https://catalog.example/books?sort=title",
  )
  let origin = Url::parse(request.url)
  let (verb, upload, accept) = https2_request_shape(request)
  assert_true(verb is @http.Head && upload is None)
  let reply = @http2.server_settings_frame() +
    @http2.encode_headers(
      1,
      200,
      [@http2.Field::{ name: "content-length", value: "42", }],
      end_stream=true,
    )
  let writes = []
  let mut offset = 0
  // Drive the same verified-origin HTTP/2 exchange below the TLS record
  // layer, without opening a socket or claiming to verify TLS.
  let result = http2_read_once(
    verb,
    origin,
    write=bytes => writes.push(bytes),
    read=limit => {
      guard limit <= reply.length() - offset else {
        fail("read past the final HEAD response")
      }
      let chunk = reply[offset:offset + limit].to_owned()
      offset += limit
      Some(chunk)
    },
    max_body_bytes=0,
    timeout_ms=1000,
    receive_window=h2_once_large_window,
    upload~,
    accept~,
    verified_https=true,
    decode=h2_once_decode_buffered,
  )
  assert_eq(offset, reply.length())
  assert_eq(writes.length(), 4)
  let server = @http2.Http2Conn::new()
  for bytes in writes {
    server.feed(bytes)
  }
  assert_true(server.next() is Some(@http2.Event::SettingsAck))
  assert_true(server.next() is Some(@http2.Event::WindowUpdate(stream_id=0)))
  guard server.next() is Some(@http2.Event::Headers(head)) else {
    fail("expected outbound HEAD")
  }
  assert_eq(head.verb, "HEAD")
  assert_eq(head.scheme, "https")
  assert_eq(head.authority, Some("catalog.example"))
  assert_eq(head.target, "/books?sort=title")
  assert_false(head.has_body)
  assert_eq(result.head.status, 200)
  assert_eq(result.head.fields.map(field => (field.name, field.value)), [
    ("content-length", "42"),
  ])
  assert_eq(result.body, b"")
}

///|
async test "HTTPS2 HEAD accepts no custom request headers or content" {
  let head = Request::new(verb="HEAD", url="https://catalog.example/books")
  for
    rejected in [
      head.header("x-example", "application/json"),
      { ..head, body: b"unsupported", },
    ] {
    let blocked = try {
      // The public path must reject before attempting to acquire this peer.
      ignore(Client::new().send_https2_once(rejected, peer="not-numeric"))
      false
    } catch {
      ClientError::Io(_) => true
      _ => false
    }
    assert_true(blocked)
  }
}
