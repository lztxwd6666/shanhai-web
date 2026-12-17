///|
async test "verified-origin POST sends two DATA frames only when initial stream credit fits" {
  let payload = Bytes::make(20480, b'x')
  for credit in [20479, 20480] {
    let wire = @buffer.Buffer()
    @http2.encode_frame(
      wire,
      Settings,
      0,
      0,
      @http2.encode_settings([
        @http2.Setting::{
          id: @http2.setting_initial_window_size(),
          value: credit,
        },
      ]),
    )
    wire.write_bytesview(@http2.encode_headers(1, 201, [], end_stream=true))
    let input = wire.to_bytes()
    let mut offset = 0
    let writes = []
    let accepted = try {
      let response = http2_read_once(
        Post,
        Url::parse("https://catalog.example/books"),
        write=bytes => writes.push(bytes),
        read=limit => {
          let chunk = input[offset:offset + limit].to_owned()
          offset += limit
          Some(chunk)
        },
        max_body_bytes=0,
        timeout_ms=1000,
        receive_window=h2_once_large_window,
        upload=Some((payload, "application/octet-stream")),
        verified_https=true,
        decode=h2_once_decode_buffered,
      )
      assert_eq(response.head.status, 201)
      true
    } catch {
      Http2GetOnceError::UnsupportedPeer => false
      err => raise err
    }
    assert_eq(accepted, credit == payload.length())
    if accepted {
      assert_eq(writes.length(), 6)
      assert_eq(
        writes[4],
        @http2.encode_data(1, payload[:16384], end_stream=false),
      )
      assert_eq(
        writes[5],
        @http2.encode_data(1, payload[16384:], end_stream=true),
      )
    } else {
      assert_eq(writes.length(), 1)
    }
  }
}
