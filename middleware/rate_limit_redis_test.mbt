///|
fn test_redis_port() -> UInt16 raise {
  let text = match @env.get_env_var("SHANHAI_REDIS_PORT") {
    Some(text) if !text.is_empty() => text
    _ => return 6379
  }
  let port = @string.parse_int(text) catch {
    _ => fail("invalid SHANHAI_REDIS_PORT")
  }
  guard port > 0 && port <= 65535 else { fail("invalid SHANHAI_REDIS_PORT") }
  port.to_uint16()
}

///|
async test "redis rate limit validates configuration and missing identity" {
  let pool = @redis.Pool::new(
    port=test_redis_port(),
    max_size=1,
    timeout_ms=200,
  )
  defer pool.close()
  let key : (@web.Request) -> String = fn(_req) { "client" }
  assert_true(redis_rate_limit(pool~, limit=0L, window_ms=1000L, key~) is None)
  assert_true(redis_rate_limit(pool~, limit=1L, window_ms=0L, key~) is None)
  assert_true(
    redis_rate_limit(pool~, limit=1L, window_ms=1000L, key~, prefix="") is None,
  )
  let layer_opt = redis_rate_limit_identity(pool~, limit=1L, window_ms=1000L)
  let layer = if layer_opt is Some(layer) {
    layer
  } else {
    fail("valid identity limiter")
  }
  let app = @web.App::new()
    .wrap(layer)
    .try_get("/report", _ => @web.Response::text("ok"))
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/report",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  assert_eq(app.handle(req).inner().status().code, 403)
}

///|
async test "redis fixed window shares limits across pools and resets" {
  let port = test_redis_port()
  let pool_a = @redis.Pool::new(port~, max_size=2, timeout_ms=500)
  let pool_b = @redis.Pool::new(port~, max_size=2, timeout_ms=500)
  defer pool_a.close()
  defer pool_b.close()
  // Skip when no local Redis is configured; a configured port must work.
  let configured = match @env.get_env_var("SHANHAI_REDIS_PORT") {
    Some(text) if !text.is_empty() => true
    _ => false
  }
  let connected = try {
    let probe = @redis.Conn::connect(port~, timeout_ms=500)
    probe.close()
    true
  } catch {
    _ =>
      if configured {
        fail("configured Redis is unavailable")
      } else {
        false
      }
  }
  if !connected {
    return
  }
  let bucket = "shanhai-rate-test-" + @util.now_millis().to_string()
  let key : (@web.Request) -> String = fn(_req) { bucket }
  let layer_a_opt = redis_rate_limit(
    pool=pool_a,
    limit=2L,
    window_ms=300L,
    key~,
    prefix="test:",
  )
  let layer_a = if layer_a_opt is Some(layer) {
    layer
  } else {
    fail("valid limiter a")
  }
  let layer_b_opt = redis_rate_limit(
    pool=pool_b,
    limit=2L,
    window_ms=300L,
    key~,
    prefix="test:",
  )
  let layer_b = if layer_b_opt is Some(layer) {
    layer
  } else {
    fail("valid limiter b")
  }
  let app_a = @web.App::new()
    .wrap(layer_a)
    .try_get("/report", _ => @web.Response::text("ok"))
  let app_b = @web.App::new()
    .wrap(layer_b)
    .try_get("/report", _ => @web.Response::text("ok"))
  let request = fn() {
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
  assert_eq(app_a.handle(request()).inner().status().code, 200)
  assert_eq(app_b.handle(request()).inner().status().code, 200)
  let limited = app_a.handle(request()).inner()
  assert_eq(limited.status().code, 429)
  let retry = limited.headers().get("Retry-After")
  assert_true(retry is Some(_))
  @async.sleep(350)
  assert_eq(app_b.handle(request()).inner().status().code, 200)
}
