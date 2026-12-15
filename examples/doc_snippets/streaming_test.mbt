///|
/// Use the HTTP/1.1 driver: it applies the route's limit before dispatch
/// and supplies the live payload that a buffered test request cannot.
async fn upload(input : Bytes) -> String {
  let app = @doc_snippets.streaming_body(@web.App::new())
  let io = @server.ScriptedTransport::new(
    b"POST /upload HTTP/1.1\r\nHost: a\r\n" + input,
  )
  @server.serve_connection(
    app,
    @server.Connection::new(io),
    @server.Config::new(),
  )
  @utf8.decode_lossy(io.written())
}

///|
async test "README upload accepts exactly 8 MiB and rejects one byte more" {
  let accepted = upload(
    b"Content-Length: 8388608\r\n\r\n" + Bytes::make(8 * 1024 * 1024, b'x'),
  )
  assert_true(accepted.has_prefix("HTTP/1.1 200 "), msg=accepted)
  assert_true(accepted.has_suffix("\r\n\r\ngot 8388608 bytes"), msg=accepted)
  let rejected = upload(b"Content-Length: 8388609\r\n\r\n")
  assert_true(rejected.has_prefix("HTTP/1.1 413 "), msg=rejected)
}

///|
async test "README upload counts only content bytes across chunks" {
  let response = upload(
    b"Transfer-Encoding: chunked\r\n\r\n2\r\nab\r\n3\r\ncde\r\n0\r\n\r\n",
  )
  assert_true(response.has_prefix("HTTP/1.1 200 "), msg=response)
  assert_true(response.has_suffix("\r\n\r\ngot 5 bytes"), msg=response)
}

///|
async test "README upload distinguishes an incomplete body from a size error" {
  let response = upload(b"Content-Length: 5\r\n\r\nabc")
  assert_true(response.has_prefix("HTTP/1.1 400 "), msg=response)
}
