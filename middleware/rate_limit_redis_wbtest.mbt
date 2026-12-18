///|
fn redis_rate_request() -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/report",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
async test "redis limiter uses the script reply for admission and Retry-After" {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let port = server.local_addr().port
  let pool = @redis.Pool::new(port~, max_size=1, timeout_ms=1000)
  defer pool.close()
  let key : (@web.Request) -> String = fn(_req) { "client" }
  let layer_opt = redis_rate_limit(
    pool~,
    limit=2L,
    window_ms=300L,
    key~,
    prefix="test:",
  )
  let layer = if layer_opt is Some(layer) {
    layer
  } else {
    fail("valid limiter")
  }
  let app = @web.App::new()
    .wrap(layer)
    .try_get("/report", _ => @web.Response::text("ok"))
  let expected = @redis.Command::new([
    "EVAL", redis_rate_limit_script, "1", "test:client", "300", "2",
  ]).encode()
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let client = group.spawn(async fn() {
        let first = app.handle(redis_rate_request()).inner()
        let second = app.handle(redis_rate_request()).inner()
        (
          first.status().code,
          second.status().code,
          second.headers().get("Retry-After"),
        )
      })
      let peer = server.accept()
      defer peer.close()
      for reply in [b":0\r\n", b":1500\r\n"] {
        assert_eq(peer.read_exactly(expected.length()), expected)
        peer.write(reply)
      }
      let (first, second, retry) = client.wait()
      assert_eq(first, 200)
      assert_eq(second, 429)
      assert_eq(retry, Some("2"))
    })
  })
}

///|
async test "redis limiter chooses fail-closed or fail-open on backend failure" {
  let reservation = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let dead_port = reservation.local_addr().port
  reservation.close()
  for
    (failure, status, handled) in [
      (RateLimitBackendFailure::Reject, 503, 0),
      (RateLimitBackendFailure::Allow, 200, 1),
    ] {
    let pool = @redis.Pool::new(port=dead_port, max_size=1, timeout_ms=300)
    defer pool.close()
    let key : (@web.Request) -> String = fn(_req) { "client" }
    let layer_opt = redis_rate_limit(
      pool~,
      limit=1L,
      window_ms=300L,
      key~,
      failure~,
    )
    let layer = if layer_opt is Some(layer) {
      layer
    } else {
      fail("valid limiter")
    }
    let mut calls = 0
    let app = @web.App::new()
      .wrap(layer)
      .try_get("/report", _ => {
        calls += 1
        @web.Response::text("ok")
      })
    let response = app.handle(redis_rate_request()).inner()
    assert_eq(response.status().code, status)
    assert_eq(calls, handled)
  }
}
