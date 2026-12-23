///|
fn mux_unit_url() -> Url raise {
  Url::parse("https://example.test/upload?x=1") catch {
    _ => fail("url")
  }
}

///|
fn mux_parse_frames(bytes : Bytes) -> Array[@http2.Frame] raise {
  let frames = []
  let mut offset = 0
  while offset < bytes.length() {
    let parsed = @http2.parse_frame(bytes[offset:], max_frame_size=16384) catch {
      _ => fail("frame parse failed")
    }
    match parsed {
      @http2.Parsed::Frame(frame, used) => {
        frames.push(frame)
        offset += used
      }
      _ => fail("incomplete frame")
    }
  }
  frames
}

///|
fn mux_expect_head_error(run : () -> Unit raise) -> String {
  let message = try {
    run()
    "<no error>"
  } catch {
    MuxIssue(MuxProtocol(message)) => message
    _ => "<other error>"
  }
  message
}

///|
test "mux trust and transport eligibility reject unsupported shapes" {
  let client = Client::new()
  let url = mux_unit_url()
  assert_eq(client.mux_trust_key(), Some("system"))
  assert_eq(
    client.tls_root("/tmp/ca.pem").mux_trust_key(),
    Some("ca:/tmp/ca.pem"),
  )
  assert_eq(client.tls_no_verify().mux_trust_key(), None)
  if verified_client_available(0, 1) == 1 {
    assert_true(client.mux_transport_ok(url))
  }
  if verified_client_available(1, 1) == 1 {
    assert_true(client.tls_root("/tmp/ca.pem").mux_transport_ok(url))
  }
  assert_false(client.tls_no_verify().mux_transport_ok(url))
  let proxy = HttpForwardProxy::parse("http://127.0.0.1:3128") catch {
    _ => fail("proxy")
  }
  assert_false(client.https_connect_proxy(proxy).mux_transport_ok(url))
  assert_false(client.http_forward_proxy(proxy).mux_transport_ok(url))
  assert_false(client.timeout_ms(0).mux_transport_ok(url))
  assert_false(client.max_body_bytes(-1L).mux_transport_ok(url))
  assert_false(client.max_body_bytes(2147483648L).mux_transport_ok(url))
  assert_false({ ..client, max_idle_per_host: 0, }.mux_transport_ok(url))
  assert_false(client.mux_transport_ok({ ..url, scheme: "http", }))
  assert_false(client.mux_transport_ok({ ..url, port: 0, }))
  assert_false(client.mux_transport_ok({ ..url, path: "relative", }))
  assert_false(client.mux_transport_ok({ ..url, path: "/a b", }))
  assert_false(
    client.mux_transport_ok({
      ..url,
      host: "bad_host.test",
      authority: "bad_host.test",
    }),
  )
  assert_false(
    client.mux_transport_ok({
      ..url,
      host: "127.0.0.1",
      authority: "127.0.0.1",
    }),
  )
  let cookied = Client::new()
  cookied.store_cookie("example.test", "a=b; Path=/")
  assert_false(cookied.mux_transport_ok(url))
  assert_true(mux_cookie_eligible(Some("theme=light")))
  assert_false(mux_cookie_eligible(Some("theme=" + "x".repeat(4096))))
  if verified_client_available(0, 1) == 1 {
    assert_true(cookied.mux_transport_ok(url, allow_jar=true))
    assert_true(
      cookied.mux_eligible(Request::new(verb="GET", url=url.to_string()), url),
    )
  }
  let head_shape = Request::new(verb="HEAD", url=url.to_string())
  assert_false(
    client.mux_eligible(
      Request::new(verb="GET", url=url.to_string()).header("X-Test", "1"),
      url,
    ),
  )
  let empty_post = Request::new(verb="POST", url=url.to_string())
  assert_false(client.mux_eligible(empty_post.body(b"data"), url))
  if verified_client_available(0, 1) == 1 {
    assert_true(client.mux_transport_ok(url))
    assert_true(client.mux_eligible(head_shape, url))
    // Direct zero-byte POST is an explicitly supported default shape.
    assert_true(client.mux_eligible(empty_post, url))
  }
}

///|
test "mux freshness, retry classification, and errors stay bounded" {
  assert_true(h2_mux_fresh(0L, 0L))
  assert_true(h2_mux_fresh(0L, 119_999L))
  assert_false(h2_mux_fresh(0L, 120_000L))
  assert_false(h2_mux_fresh(-1L, 0L))
  assert_false(h2_mux_fresh(10L, 9L))
  assert_true(mux_retryable_error(ClientError::Io("connection closed")))
  assert_true(mux_retryable_error(ClientError::Io("connection goaway 0")))
  assert_true(mux_retryable_error(ClientError::Io("connection failed")))
  assert_false(mux_retryable_error(ClientError::Io("other")))
  assert_false(mux_retryable_error(ClientError::Timeout))
  assert_false(mux_retryable_error(ClientError::BodyTooLarge(1L)))
  assert_false(mux_retryable_error(ClientError::Connect("x")))
  assert_false(mux_retryable_error(ClientError::BadUrl("x")))
  assert_true(
    H2MuxIssue::MuxBodyTooLarge(9L).client_error()
    is ClientError::BodyTooLarge(9L),
  )
  let reset = H2MuxIssue::MuxReset(2).client_error()
  assert_true(
    match reset {
      ClientError::Io(message) => message.contains("HTTP/2 stream reset 2")
      _ => false
    },
  )
  let goaway = H2MuxIssue::MuxGoaway(0).client_error()
  assert_true(
    match goaway {
      ClientError::Io(message) => message.contains("HTTP/2 connection goaway")
      _ => false
    },
  )
  let closed = H2MuxIssue::MuxClosed.client_error()
  assert_true(
    match closed {
      ClientError::Io(message) => message == "HTTP/2 connection closed"
      _ => false
    },
  )
  let protocol = H2MuxIssue::MuxProtocol("bad").client_error()
  assert_true(
    match protocol {
      ClientError::Io(message) => message.contains("HTTP/2 protocol error: bad")
      _ => false
    },
  )
}

///|
async fn expect_upload_io(message : String, run : async () -> Unit) -> Unit {
  let got = try {
    run()
    "<no error>"
  } catch {
    ClientError::Io(value) => value
    _ => "<other>"
  }
  assert_eq(got, message)
}

///|
async test "send_h2_upload validates shape, trust, content type, and headers before dialing" {
  let url = "https://example.test/upload"
  let client = Client::new().timeout_ms(2000)
  defer client.close()
  let no_chunks : async () -> Bytes? = async fn() {
    @async.pause()
    None
  }
  expect_upload_io(
    "streaming upload requires POST with an empty buffered body",
    async fn() {
      ignore(
        client.send_h2_upload(
          Request::new(verb="GET", url~),
          content_type="text/plain",
          next_chunk=no_chunks,
        ),
      )
    },
  )
  expect_upload_io(
    "streaming upload requires POST with an empty buffered body",
    async fn() {
      ignore(
        client.send_h2_upload(
          Request::new(verb="POST", url~).body(b"x"),
          content_type="text/plain",
          next_chunk=no_chunks,
        ),
      )
    },
  )
  if verified_client_available(0, 1) != 1 {
    return
  }
  let proxy = HttpForwardProxy::parse("http://127.0.0.1:3128") catch {
    _ => fail("proxy")
  }
  let post = Request::new(verb="POST", url~)
  for
    candidate in [
      client.tls_no_verify(),
      client.http_forward_proxy(proxy),
      Client::new().timeout_ms(2000).max_body_bytes(-1L),
    ] {
    expect_upload_io("streaming upload requires direct verified HTTPS HTTP/2", async fn() {
      ignore(
        candidate.send_h2_upload(
          post,
          content_type="text/plain",
          next_chunk=no_chunks,
        ),
      )
    })
  }
  for content_type in ["", " text/plain", "a".repeat(257), "text/\u{0001}"] {
    expect_upload_io("streaming upload requires a valid Content-Type", async fn() {
      ignore(client.send_h2_upload(post, content_type~, next_chunk=no_chunks))
    })
  }
  expect_upload_io("streaming upload content-length must be nonnegative", async fn() {
    ignore(
      client.send_h2_upload(
        post,
        content_type="text/plain",
        content_length=-1L,
        next_chunk=no_chunks,
      ),
    )
  })
  for
    candidate in [
      post.header("X-Test", "1"),
      post.header("Accept", "text/plain").header("accept", "text/plain"),
      post.header("Accept", "bad\r\n"),
    ] {
    expect_upload_io(
      "streaming upload allows only one optional Accept header",
      async fn() {
        ignore(
          client.send_h2_upload(
            candidate,
            content_type="text/plain",
            next_chunk=no_chunks,
          ),
        )
      },
    )
  }
}

///|
test "mux request head encoders validate inputs and split large field blocks" {
  let origin = mux_unit_url()
  let get_frames = mux_parse_frames(
    encode_mux_request_head(origin, 1, @http.Get, None, Some("text/plain")) catch {
      _ => fail("GET head")
    },
  )
  assert_eq(get_frames.length(), 1)
  assert_true(get_frames[0].header.kind is Headers)
  assert_eq(get_frames[0].header.stream_id, 1)
  assert_true((get_frames[0].header.flags & @http2.flag_end_stream()) != 0)
  assert_true((get_frames[0].header.flags & @http2.flag_end_headers()) != 0)
  let post_frames = mux_parse_frames(
    encode_mux_request_head(
      origin,
      3,
      @http.Post,
      Some((b"hi", "application/octet-stream")),
      None,
    ) catch {
      _ => fail("POST head")
    },
  )
  assert_true((post_frames[0].header.flags & @http2.flag_end_stream()) == 0)
  let long_target = { ..origin, path: "/" + "a".repeat(8193), }
  assert_eq(
    mux_expect_head_error(fn() raise {
      ignore(encode_mux_request_head(long_target, 1, @http.Get, None, None))
    }),
    "request head exceeds budget",
  )
  let long_authority = { ..origin, authority: "a".repeat(1025), }
  assert_eq(
    mux_expect_head_error(fn() raise {
      ignore(encode_mux_request_head(long_authority, 1, @http.Get, None, None))
    }),
    "request head exceeds budget",
  )
  for path in ["relative", "/a b"] {
    assert_eq(
      mux_expect_head_error(fn() raise {
        ignore(
          encode_mux_request_head({ ..origin, path, }, 1, @http.Get, None, None),
        )
      }),
      "invalid request target",
    )
  }
  assert_eq(
    mux_expect_head_error(fn() raise {
      ignore(
        encode_mux_request_head(
          origin,
          1,
          @http.Post,
          Some((b"", " text/plain")),
          None,
        ),
      )
    }),
    "invalid content-type",
  )
  let long_fields : Array[@http2.Field] = [
    @http2.Field::{ name: ":method", value: "GET", },
    @http2.Field::{ name: "x-big", value: "0123456789abcdef".repeat(5000), },
  ]
  let split = mux_parse_frames(
    encode_client_head_frames(1, long_fields, end_stream=true),
  )
  assert_true(split.length() > 2)
  assert_true(split[0].header.kind is Headers)
  assert_true((split[0].header.flags & @http2.flag_end_stream()) != 0)
  assert_true((split[0].header.flags & @http2.flag_end_headers()) == 0)
  for i in 1..<split.length() {
    assert_true(split[i].header.kind is Continuation)
    assert_eq(split[i].header.stream_id, 1)
  }
  let last = split[split.length() - 1]
  assert_true((last.header.flags & @http2.flag_end_headers()) != 0)
}

///|
test "mux upload head encoder validates content type, length, target, and accept" {
  let origin = mux_unit_url()
  let with_accept = mux_parse_frames(
    encode_mux_upload_head(
      origin,
      1,
      "text/plain",
      Some(5L),
      Some("text/plain"),
    ) catch {
      _ => fail("upload head")
    },
  )
  assert_true(with_accept[0].header.kind is Headers)
  assert_true((with_accept[0].header.flags & @http2.flag_end_stream()) == 0)
  let no_length = mux_parse_frames(
    encode_mux_upload_head(origin, 3, "text/plain", None, None) catch {
      _ => fail("upload head without length")
    },
  )
  assert_true(no_length[0].header.kind is Headers)
  for content_type in ["", " text/plain", "a".repeat(257)] {
    assert_eq(
      mux_expect_head_error(fn() raise {
        ignore(encode_mux_upload_head(origin, 1, content_type, None, None))
      }),
      "invalid content-type",
    )
  }
  assert_eq(
    mux_expect_head_error(fn() raise {
      ignore(encode_mux_upload_head(origin, 1, "text/plain", Some(-1L), None))
    }),
    "negative content-length",
  )
  assert_eq(
    mux_expect_head_error(fn() raise {
      ignore(
        encode_mux_upload_head(
          { ..origin, path: "/" + "a".repeat(8193), },
          1,
          "text/plain",
          None,
          None,
        ),
      )
    }),
    "request head exceeds budget",
  )
  for path in ["relative", "/a b"] {
    assert_eq(
      mux_expect_head_error(fn() raise {
        ignore(
          encode_mux_upload_head(
            { ..origin, path, },
            1,
            "text/plain",
            None,
            None,
          ),
        )
      }),
      "invalid request target",
    )
  }
}

///|
fn mux_unit_frame(
  kind : @http2.FrameType,
  flags : Int32,
  payload : Bytes,
) -> @http2.Frame {
  @http2.Frame::{
    header: @http2.FrameHeader::{
      length: payload.length(),
      kind,
      flags,
      stream_id: 1,
    },
    payload,
  }
}

///|
fn mux_expect_block_error(frames : Array[@http2.Frame]) -> String {
  let message = try {
    ignore(header_block_bytes(frames))
    "<no error>"
  } catch {
    MuxIssue(MuxProtocol(message)) => message
    _ => "<other error>"
  }
  message
}

///|
test "mux header block assembly strips padding and priority and validates frames" {
  let block = header_block_bytes([
    mux_unit_frame(
      Headers,
      @http2.flag_padded() | @http2.flag_priority(),
      b"\x01\x00\x00\x00\x00\x00ab\x00",
    ),
    mux_unit_frame(Continuation, 0, b"cd"),
  ]) catch {
    _ => fail("header block")
  }
  assert_eq(block, b"abcd")
  assert_eq(
    mux_expect_block_error([mux_unit_frame(Headers, @http2.flag_padded(), b"")]),
    "padded HEADERS missing pad",
  )
  assert_eq(
    mux_expect_block_error([
      mux_unit_frame(Headers, @http2.flag_padded(), b"\x05\x80"),
    ]),
    "HEADERS padding overflow",
  )
  assert_eq(
    mux_expect_block_error([
      mux_unit_frame(Headers, @http2.flag_priority(), b"ab"),
    ]),
    "HEADERS priority truncated",
  )
}

///|
fn mux_unit_stream(verb : @http.Method, body_len : Int32) -> H2MuxStream {
  {
    id: 1,
    verb,
    max_body_bytes: 10,
    head: None,
    body: @buffer.Buffer(),
    body_len,
    pull_response: false,
    delivery: None,
    complete: false,
    failure: None,
    send_window: 65535L,
    upload: b"",
    upload_offset: 0,
    upload_present: false,
    head_bytes: b"",
    head_sent: false,
    upload_stream: None,
    content_length: None,
    upload_done: false,
    upload_total: 0L,
    pending_chunk: b"",
    pending_offset: 0,
  }
}

///|
fn mux_unit_response_head(
  status : Int32,
  fields~ : Array[@http2.Field],
) -> @http2.ClientResponseHead raise {
  let all = [@http2.Field::{ name: ":status", value: status.to_string(), }]
  for field in fields {
    all.push(field)
  }
  match @http2.parse_client_response_head(all) {
    Some(head) => head
    None => fail("valid response head")
  }
}

///|
test "mux treats explicit zero response length as an exact empty body" {
  let zero = @http2.Field::{ name: "content-length", value: "0", }
  assert_false(
    response_length_error(
      mux_unit_stream(@http.Post, 0),
      mux_unit_response_head(303, fields=[zero]),
    ),
  )
}

///|
test "mux response length checks compare declared length and reject conflicts" {
  let length_field = @http2.Field::{ name: "content-length", value: "5", }
  assert_false(
    response_length_error(
      mux_unit_stream(@http.Head, 3),
      mux_unit_response_head(200, fields=[length_field]),
    ),
  )
  for status in [204, 205, 304] {
    assert_false(
      response_length_error(
        mux_unit_stream(@http.Get, 3),
        mux_unit_response_head(status, fields=[length_field]),
      ),
    )
  }
  assert_false(
    response_length_error(
      mux_unit_stream(@http.Get, 3),
      mux_unit_response_head(200, fields=[]),
    ),
  )
  assert_false(
    response_length_error(
      mux_unit_stream(@http.Get, 5),
      mux_unit_response_head(200, fields=[length_field]),
    ),
  )
  assert_true(
    response_length_error(
      mux_unit_stream(@http.Get, 3),
      mux_unit_response_head(200, fields=[length_field]),
    ),
  )
  assert_true(
    response_length_error(
      mux_unit_stream(@http.Get, 3),
      mux_unit_response_head(200, fields=[
        length_field,
        @http2.Field::{ name: "content-length", value: "6", },
      ]),
    ),
  )
  assert_true(
    response_length_error(
      mux_unit_stream(@http.Get, 3),
      mux_unit_response_head(200, fields=[
        @http2.Field::{ name: "content-length", value: "abc", },
      ]),
    ),
  )
}

///|
test "unknown upload may inspect EOF after using exact stream credit" {
  let exhausted = 12 - 12
  assert_true(h2_upload_can_pull(exhausted, None, 12L, true))
  assert_false(h2_upload_can_pull(exhausted, None, 12L, false))
  assert_true(h2_upload_can_pull(exhausted, Some(12L), 12L, false))
  assert_false(h2_upload_can_pull(exhausted, Some(13L), 12L, true))
}
