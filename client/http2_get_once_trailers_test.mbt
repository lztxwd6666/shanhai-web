///|
async test "one-shot HTTP/2 GET keeps terminal report trailers separate" {
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.server_settings_frame())
  out.write_bytesview(@http2.settings_ack_frame())
  out.write_bytesview(
    @http2.encode_headers(
      1,
      200,
      [
        @http2.Field::{ name: "content-length", value: "5", },
        { name: "trailer", value: "server-timing", },
      ],
      end_stream=false,
    ),
  )
  out.write_bytesview(@http2.encode_data(1, b"books"[:], end_stream=false))
  let fields = @http2.encode_fields([
    @http2.Field::{ name: "server-timing", value: "catalog;dur=12", },
  ])
  @http2.encode_frame(out, Headers, @http2.flag_end_stream(), 1, fields[:3])
  @http2.encode_frame(
    out,
    Continuation,
    @http2.flag_end_headers(),
    1,
    fields[3:],
  )
  let response = out.to_bytes()
  let mut offset = 0
  let writes = []
  let result = http2_get_once_with_trailers(
    Url::parse("http://catalog.example/books"),
    write=bytes => writes.push(bytes),
    read=limit => {
      guard offset + limit <= response.length() else {
        fail("read past terminal response trailers")
      }
      let chunk = response[offset:offset + limit].to_owned()
      offset += limit
      Some(chunk)
    },
    max_body_bytes=5,
    timeout_ms=1000,
  )
  assert_eq(result.response.head.status, 200)
  assert_eq(result.response.head.fields.map(f => f.name), [
    "content-length", "trailer",
  ])
  assert_eq(result.response.body, b"books")
  assert_eq(result.trailers.map(f => (f.name, f.value)), [
    ("server-timing", "catalog;dur=12"),
  ])
  assert_eq(result.response.consumed_frames, 4)
  assert_eq(writes.length(), 3)
  assert_eq(offset, response.length())
}
