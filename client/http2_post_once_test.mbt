///|
async test "bounded HTTP/2 POST does not submit when peer stream credit is smaller than its body" {
  let wire = @buffer.Buffer()
  @http2.encode_frame(
    wire,
    Settings,
    0,
    0,
    @http2.encode_settings([
      @http2.Setting::{ id: @http2.setting_initial_window_size(), value: 4, },
    ]),
  )
  let input = wire.to_bytes()
  let mut offset = 0
  let writes = []
  let refused = try {
    ignore(
      http2_post_once(
        Url::parse("http://catalog.example/books"),
        b"books",
        content_type="text/plain",
        write=bytes => writes.push(bytes),
        read=limit => {
          let chunk = input[offset:offset + limit].to_owned()
          offset += limit
          Some(chunk)
        },
        max_body_bytes=64,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    Http2GetOnceError::UnsupportedPeer => true
    _ => false
  }
  assert_true(refused)
  assert_eq(writes, [@http2.client_start_bytes()])
}
