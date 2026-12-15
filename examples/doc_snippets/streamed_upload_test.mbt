///|
async test "TestKit does not attach a request body stream" {
  let app = @web.App::new().try_post(
    "/upload",
    req => {
      guard req.body_stream() is Some(body) else {
        raise @web.HttpError::Internal("missing upload stream")
      }
      let mut count = 0L
      while body.read(max_len=8192) is Some(part) {
        count = count + part.length().to_int64()
      }
      @web.Response::text(count.to_string())
    },
    streaming=true,
  )

  let response = @testkit.TestRequest::new(@http.Post, "/upload")
    .with_body(b"abc")
    .send(app)
  assert_eq(response.status(), 500)

  let wire = @server.ScriptedTransport::new(
    b"POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Length: 3\r\nConnection: close\r\n\r\nabc",
  )
  let connection = @server.Connection::new(wire)
  @server.serve_connection(app, connection, @server.Config::new())
  let reply = @utf8.decode(wire.written())
  assert_true(reply.has_prefix("HTTP/1.1 200 OK\r\n"))
  assert_true(reply.has_suffix("\r\n\r\n3"))
}
