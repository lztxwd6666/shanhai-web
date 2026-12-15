///|
/// Keep a second call ready in the connection buffer. Checking the handler
/// counter catches a driver that calls it even if no more bytes can be sent.
async fn check_terminal_response(response : @web.Response) -> String {
  let calls = @ref.Ref(0)
  let app = @web.App::new().try_get("/", _ => {
    calls.val = calls.val + 1
    response
  })
  let (out, _) = drive(
    app, b"GET / HTTP/1.1\r\nHost: a\r\n\r\nGET / HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  assert_eq(calls.val, 1)
  @utf8.decode_lossy(out)
}

///|
async test "unknown stream length is omitted for HEAD, not represented as zero" {
  let app = @web.App::new().try_get("/", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"hello")
    })
  })
  let (out, _) = drive(app, b"HEAD / HTTP/1.1\r\nHost: a\r\n\r\n")
  let text = @utf8.decode_lossy(out)
  assert_true(text.has_suffix("\r\n\r\n"))
  assert_false(text.contains("Content-Length:"), msg=text)
  assert_false(text.contains("Transfer-Encoding:"), msg=text)
}

///|
async test "an HTTP/1.0 stream ends on close even if keep-alive was requested" {
  let app = @web.App::new().try_get("/", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"hello")
    }).set_cookie("id=1")
  })
  let (out, _) = drive(
    app, b"GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\nGET / HTTP/1.0\r\n\r\n",
  )
  let text = @utf8.decode_lossy(out)
  assert_true(text.has_suffix("\r\n\r\nhello"), msg=text)
  assert_eq(text.split("HTTP/1.0 200").count() - 1, 1)
  assert_true(text.contains("Set-Cookie: id=1\r\n"), msg=text)
  assert_false(text.contains("Content-Length:"), msg=text)
  assert_false(text.contains("Transfer-Encoding:"), msg=text)
}

///|
async test "a failed streaming producer stops the driver, not just the underlying transport" {
  let text = check_terminal_response(
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"hi")
      raise Failure("finished early")
    }),
  )
  assert_true(text.has_suffix("2\r\nhi\r\n"), msg=text)
}

///|
async test "a producer that writes too much or too little cannot reuse the connection" {
  for length in [3L, 8L] {
    let text = check_terminal_response(
      @web.Response::stream(
        async fn(sink) { @web.BodySink::write(sink, b"hello") },
        length~,
      ),
    )
    let body = if length == 3L { "hel" } else { "hello" }
    assert_true(text.has_suffix("\r\n\r\n" + body), msg=text)
  }
}

///|
async test "a takeover handler returning is the end of HTTP dispatch" {
  let text = check_terminal_response(
    @web.Response::new(101).upgrade(async fn(sink, _read) {
      @web.BodySink::write(sink, b"done")
    }),
  )
  assert_true(text.has_suffix("\r\n\r\ndone"), msg=text)
}

///|
async test "response Connection options are honored even across fields" {
  let response = @web.Response::text("bye")
    .header("Connection", "other")
    .header("Connection", "another, CLOSE")
  let text = check_terminal_response(response)
  assert_true(text.has_suffix("\r\n\r\nbye"))
}

///|
async test "a successful chunked response permits a subsequent request" {
  let app = @web.App::new().try_get("/", _ => {
    @web.Response::stream(async fn(sink) { @web.BodySink::write(sink, b"ok") })
  })
  let (out, _) = drive(
    app, b"GET / HTTP/1.1\r\nHost: a\r\n\r\nGET / HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let text = @utf8.decode_lossy(out)
  assert_eq(text.split("2\r\nok\r\n0\r\n\r\n").count() - 1, 2)
}

///|
async test "a replacement stream does not prepend a stale buffered body" {
  let app = @web.App::new().try_get("/", _ => {
    @web.Response::text("old").with_stream(async fn(sink) {
      @web.BodySink::write(sink, b"new")
    })
  })
  let (out, _) = drive(app, b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
  let text = @utf8.decode_lossy(out)
  assert_true(text.has_suffix("\r\n\r\n3\r\nnew\r\n0\r\n\r\n"), msg=text)
}
