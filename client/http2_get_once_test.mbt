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

///|
async test "graceful HTTP/2 GOAWAY lets the accepted GET finish" {
  let bytes = @http2.server_settings_frame() +
    @http2.goaway_frame(1, @http2.error_no_error()) +
    @http2.encode_response(1, 200, [], b"books", max_frame_size=16384)
  let mut offset = 0
  let result = http2_get_once(
    Url::parse("http://catalog.example/books"),
    write=_ => (),
    read=limit => {
      let chunk = bytes[offset:offset + limit].to_owned()
      offset += limit
      Some(chunk)
    },
    max_body_bytes=5,
    timeout_ms=1000,
  )
  assert_eq(result.body, b"books")
  assert_eq(offset, bytes.length())
}

///|
async test "HTTP/2 GOAWAY reports an unprocessed GET without retrying" {
  let bytes = @http2.server_settings_frame() +
    @http2.goaway_frame(0, @http2.error_no_error())
  let mut offset = 0
  let mut writes = 0
  let stopped = try {
    ignore(
      http2_get_once(
        Url::parse("http://catalog.example/books"),
        write=_ => writes += 1,
        read=limit => {
          let chunk = bytes[offset:offset + limit].to_owned()
          offset += limit
          Some(chunk)
        },
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    Http2GetOnceError::PeerGoaway(last_stream_id=0, error_code=0) => true
    _ => false
  }
  assert_true(stopped)
  assert_eq(writes, 3)
  assert_eq(offset, bytes.length())
}

///|
async test "one-shot HTTP/2 GET acknowledges an ordinary peer PING" {
  let ping = b"\x00\x00\x08\x06\x00\x00\x00\x00\x00catalog!"
  let ack = b"\x00\x00\x08\x06\x01\x00\x00\x00\x00catalog!"
  let prefix = @http2.server_settings_frame() + ping
  let bytes = prefix +
    @http2.encode_response(1, 200, [], b"books", max_frame_size=16384)
  let mut offset = 0
  let writes = []
  let result = http2_get_once(
    Url::parse("http://catalog.example/books"),
    write=bytes => writes.push(bytes),
    read=limit => {
      if offset >= prefix.length() {
        assert_eq(writes.length(), 4)
        assert_eq(writes[3], ack)
      }
      let chunk = bytes[offset:offset + limit].to_owned()
      offset += limit
      Some(chunk)
    },
    max_body_bytes=5,
    timeout_ms=1000,
  )
  assert_eq(result.body, b"books")
  assert_eq(writes.length(), 4)
}

///|
async test "one-shot HTTP/2 HEAD preserves representation length and stops at the head" {
  let bytes = @http2.server_settings_frame() +
    @http2.encode_headers(
      1,
      200,
      [@http2.Field::{ name: "content-length", value: "42", }],
      end_stream=true,
    )
  let mut offset = 0
  let writes = []
  let result = http2_head_once(
    Url::parse("http://catalog.example/books"),
    write=bytes => writes.push(bytes),
    read=limit => {
      guard offset + limit <= bytes.length() else {
        fail("read beyond HEAD response")
      }
      let chunk = bytes[offset:offset + limit].to_owned()
      offset += limit
      Some(chunk)
    },
    timeout_ms=1000,
  )
  assert_eq(offset, bytes.length())
  assert_eq(writes.length(), 3)
  let server = @http2.Http2Conn::new()
  server.feed(writes[0])
  server.feed(writes[1])
  server.feed(writes[2])
  assert_true(server.next() is Some(@http2.Event::SettingsAck))
  guard server.next() is Some(@http2.Event::Headers(req)) else {
    fail("expected catalog HEAD")
  }
  assert_eq(req.verb, "HEAD")
  assert_false(req.has_body)
  assert_eq(result.head.status, 200)
  assert_eq(result.head.fields.map(f => (f.name, f.value)), [
    ("content-length", "42"),
  ])
  assert_eq(result.body, b"")
}

///|
async test "opt-in HTTP/2 receive credit admits one ordinary 70 KB response" {
  let asset = Bytes::make(70000, b'x')
  let response = @http2.server_settings_frame() +
    @http2.encode_response(
      1,
      200,
      [@http2.Field::{ name: "content-length", value: "70000", }],
      asset,
      max_frame_size=16384,
    )
  let writes = []
  let mut offset = 0
  let mut peer_verified = false
  let result = http2_get_once_with_credit(
    Url::parse("http://catalog.example/assets/catalog.txt"),
    write=bytes => writes.push(bytes),
    read=limit => {
      if !peer_verified && offset >= @http2.server_settings_frame().length() {
        assert_eq(writes.length(), 4)
        assert_eq(writes[1], @http2.settings_ack_frame())
        let start = writes[0]
        let magic = @http2.client_preface()
        assert_eq(start[:magic.length()].to_owned(), magic)
        guard @http2.parse_frame(start[magic.length():], max_frame_size=16384)
          is @http2.Parsed::Frame(initial, _) else {
          fail("expected initial client settings")
        }
        let entries = @http2.decode_settings(initial.payload[:])
        assert_true(
          entries.any(entry => {
            entry.id == @http2.setting_initial_window_size() &&
            entry.value == 1048576
          }),
        )
        assert_eq(writes[2], @http2.window_update_frame(0, 1048576 - 65535))
        let peer = @http2.Http2Conn::new()
        for frame_bytes in writes {
          peer.feed(frame_bytes)
        }
        assert_true(peer.next() is Some(@http2.Event::SettingsAck))
        assert_true(
          peer.next() is Some(@http2.Event::WindowUpdate(stream_id=0)),
        )
        guard peer.next() is Some(@http2.Event::Headers(req)) else {
          fail("expected the catalog asset request")
        }
        assert_eq(req.target, "/assets/catalog.txt")
        assert_true(peer.send_credit(req.stream_id) >= asset.length())
        peer_verified = true
      }
      let chunk = response[offset:offset + limit].to_owned()
      offset += limit
      Some(chunk)
    },
    max_body_bytes=70000,
    timeout_ms=1000,
  )
  assert_eq(result.head.status, 200)
  assert_eq(result.body, asset)
  assert_eq(writes.length(), 4)
  assert_eq(offset, response.length())
}
