///|
test "scripted HTTP/2 client and server exchange one catalog response" {
  let server = Http2Conn::new()
  let decoder = Decoder::new()
  server.feed(client_start_bytes())

  let peer_start = server_settings_frame()
  guard read_client_peer_settings(peer_start[:]) is Some((entries, consumed)) else {
    fail("expected server SETTINGS")
  }
  assert_eq(consumed, peer_start.length())
  let peer = ClientPeerSettings::new().apply(entries)
  assert_eq(peer.max_concurrent_streams, Some(100U))
  server.feed(settings_ack_frame())
  assert_true(server.next() is Some(Event::SettingsAck))

  let request = @http.Request::new(
    verb=Get,
    target="/catalog?sort=title",
    version=Http11,
    headers=@http.Headers::from_array([("Accept", "text/plain")]),
    body=b"",
  )
  server.feed(
    encode_client_request_head(
      1,
      request,
      scheme="https",
      authority="books.example",
    ),
  )
  guard server.next() is Some(Event::Headers(req)) else {
    fail("expected catalog request")
  }
  assert_eq(req.target, "/catalog?sort=title")
  assert_eq(req.authority, Some("books.example"))
  assert_false(req.has_body)

  let response = encode_response(
    req.stream_id,
    200,
    [Field::{ name: "Content-Type", value: "text/plain", }],
    b"books",
    max_frame_size=default_max_frame_size,
  )
  guard parse_frame(response[:], max_frame_size=default_max_frame_size)
    is Parsed::Frame(head_frame, head_bytes) else {
    fail("expected response HEADERS")
  }
  let head = decoder.decode_client_head_frames([head_frame])
  assert_eq(head.stream_id, 1)
  assert_eq(head.head.status, 200)
  assert_eq(head.head.fields.map(f => (f.name, f.value)), [
    ("content-type", "text/plain"),
  ])
  assert_false(head.end_stream)

  guard parse_frame(
      response[head_bytes:],
      max_frame_size=default_max_frame_size,
    )
    is Parsed::Frame(data_frame, data_bytes) else {
    fail("expected response DATA")
  }
  let data = decode_client_response_data(data_frame)
  assert_eq(data.stream_id, head.stream_id)
  assert_eq(data.body, b"books")
  assert_eq(data.flow_control_bytes, 5)
  assert_true(data.end_stream)
  assert_eq(head_bytes + data_bytes, response.length())
}
