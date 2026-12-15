///|
/// The head deadline includes protocol detection. An idle new connection
/// should release its slot and close quietly even before the first read.
async test "serve_forever bounds the initial wait and serves the next client" {
  let listener = bind_test_server()
  let addr = listener.local_addr()
  let config = Config::new().max_connections(1).head_timeout_ms(100)
  let app = @web.App::new().try_get("/", _ => @web.Response::text("ok"))
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => {
        serve_forever(app, listener, config)
      })
      defer task.cancel()
      let first = @socket.Tcp::connect(addr)
      defer first.close()
      let expired = try (
        @async.with_timeout(1000, async fn() { first.read() }) is None
      ) catch {
        _ => false
      }
      assert_true(
        expired,
        msg="idle listener never released the first connection",
      )
      let next = @socket.Tcp::connect(addr)
      defer next.close()
      next.write(b"GET / HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n")
      let buf = @buffer.Buffer()
      while next.read() is Some(bytes) {
        buf.write_bytesview(bytes)
      }
      assert_true(@utf8.decode_lossy(buf.to_bytes()).has_suffix("\r\n\r\nok"))
    })
  })
}

///|
/// Programmatic configuration needs the same count and timeout checks as
/// environment overrides. The intentionally unbindable address ensures this
/// also checks that validation precedes any attempt to create the listener.
async test "run_with reports invalid limits before trying to bind" {
  let base = Config::new(host="not a listen address")
  let cases = [
    (base.max_connections(0), "max_connections"),
    (base.head_timeout_ms(-1), "head_timeout_ms"),
    (base.body_timeout_ms(0), "body_timeout_ms"),
    (base.idle_timeout_ms(0), "idle_timeout_ms"),
  ]
  for entry in cases {
    let (config, name) = entry
    let message = try {
      run_with(@web.App::new(), config~)
      "no error"
    } catch {
      StartError(message) => message
    }
    assert_eq(message, name + " must be positive")
  }
}

///|
async test "serve_forever releases a supplied listener when its configuration is invalid" {
  let listener = bind_test_server()
  let addr = listener.local_addr()
  let result = try {
    @async.with_timeout(1_000, async fn() {
      serve_forever(@web.App::new(), listener, Config::new().body_timeout_ms(0))
    })
    "no error"
  } catch {
    StartError(message) => message
    _ => "unexpected error"
  }
  assert_eq(result, "body_timeout_ms must be positive")
  assert_true(connect_refused(addr))
}
