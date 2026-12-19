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
/// Skip when no local Redis is configured; a configured port must work.
async fn redis_live_port() -> UInt16? {
  let port = test_redis_port()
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
  if connected {
    Some(port)
  } else {
    None
  }
}

///|
fn redis_live_request(identity : String?) -> @web.Request {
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
  if identity is Some(name) {
    req.extensions().set("identity", name)
  }
  req
}

///|
async test "redis fixed window shares limits across pools and resets" {
  guard redis_live_port() is Some(port) else { return }
  let pool_a = @redis.Pool::new(port~, max_size=2, timeout_ms=500)
  let pool_b = @redis.Pool::new(port~, max_size=2, timeout_ms=500)
  defer pool_a.close()
  defer pool_b.close()
  let bucket = "shanhai-rate-test-" + @util.now_millis().to_string()
  let key : (@web.Request) -> String = fn(_req) { bucket }
  let layer_a_opt = redis_rate_limit(
    pool=pool_a,
    limit=2L,
    window_ms=1_000L,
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
    window_ms=1_000L,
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
  // Redis owns the fixed window clock; wait past the whole 1 s window with a
  // 100 ms margin instead of racing a near-boundary reset.
  @async.sleep(1_100)
  assert_eq(app_b.handle(request()).inner().status().code, 200)
  println("redis rate limit live: fixed-window allow/reject/reset verified")
}

///|
async test "redis fixed window keeps a ttl and isolates keys and identities" {
  guard redis_live_port() is Some(port) else { return }
  let pool = @redis.Pool::new(port~, max_size=2, timeout_ms=500)
  defer pool.close()
  let bucket = "shanhai-rate-ttl-" + @util.now_millis().to_string()
  let key_a : (@web.Request) -> String = fn(_req) { bucket + ":a" }
  let layer_a_opt = redis_rate_limit(
    pool~,
    limit=1L,
    window_ms=1500L,
    key=key_a,
    prefix="test:",
  )
  let layer_a = if layer_a_opt is Some(layer) {
    layer
  } else {
    fail("valid limiter a")
  }
  let app_a = @web.App::new()
    .wrap(layer_a)
    .try_get("/report", _ => @web.Response::text("ok"))
  assert_eq(app_a.handle(redis_live_request(None)).inner().status().code, 200)
  let conn = @redis.Conn::connect(port~, timeout_ms=500)
  defer conn.close()
  let ttl_reply = conn.call(
    @redis.Command::new(["PTTL", "test:" + bucket + ":a"]),
  ) catch {
    _ => fail("read PTTL")
  }
  match ttl_reply {
    @redis.Reply::Integer(ms) =>
      assert_true(ms > 0L && ms <= 1500L, msg="ttl must stay within the window")
    _ => fail("expected integer PTTL")
  }
  let limited = app_a.handle(redis_live_request(None)).inner()
  assert_eq(limited.status().code, 429)
  assert_true(limited.headers().get("Retry-After") is Some(_))
  let key_b : (@web.Request) -> String = fn(_req) { bucket + ":b" }
  let layer_b_opt = redis_rate_limit(
    pool~,
    limit=1L,
    window_ms=1500L,
    key=key_b,
    prefix="test:",
  )
  let layer_b = if layer_b_opt is Some(layer) {
    layer
  } else {
    fail("valid limiter b")
  }
  let app_b = @web.App::new()
    .wrap(layer_b)
    .try_get("/report", _ => @web.Response::text("ok"))
  assert_eq(app_b.handle(redis_live_request(None)).inner().status().code, 200)
  let identity_layer_opt = redis_rate_limit_identity(
    pool~,
    limit=1L,
    window_ms=1500L,
    prefix="test-id:" + bucket + ":",
  )
  let identity_layer = if identity_layer_opt is Some(layer) {
    layer
  } else {
    fail("valid identity limiter")
  }
  let identity_app = @web.App::new()
    .wrap(identity_layer)
    .try_get("/report", _ => @web.Response::text("ok"))
  assert_eq(
    identity_app.handle(redis_live_request(None)).inner().status().code,
    403,
  )
  assert_eq(
    identity_app.handle(redis_live_request(Some("alice"))).inner().status().code,
    200,
  )
  assert_eq(
    identity_app.handle(redis_live_request(Some("alice"))).inner().status().code,
    429,
  )
  assert_eq(
    identity_app.handle(redis_live_request(Some("bob"))).inner().status().code,
    200,
  )
  println("redis rate limit live: ttl, key and identity isolation verified")
}

///|
async test "redis limiter applies failure policy to a real Redis error reply" {
  guard redis_live_port() is Some(port) else { return }
  let pool = @redis.Pool::new(port~, max_size=2, timeout_ms=500)
  defer pool.close()
  let conn = @redis.Conn::connect(port~, timeout_ms=500)
  defer conn.close()
  let stamp = @util.now_millis().to_string()
  let prefix = "test-err:" + stamp + ":"
  let cases : Array[(String, RateLimitBackendFailure, Int32, Int32)] = [
    ("reject", RateLimitBackendFailure::Reject, 503, 0),
    ("allow", RateLimitBackendFailure::Allow, 200, 1),
  ]
  for (name, failure, expected_status, expected_calls) in cases {
    // A string value makes the script's INCR fail with a real Redis error.
    ignore(
      conn.call(@redis.Command::new(["SET", prefix + name, "not-an-integer"])) catch {
        _ => fail("seed wrong-type key")
      },
    )
    let key : (@web.Request) -> String = fn(_req) { name }
    let layer_opt = redis_rate_limit(
      pool~,
      limit=1L,
      window_ms=1000L,
      key~,
      prefix~,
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
    let response = app.handle(redis_live_request(None)).inner()
    assert_eq(response.status().code, expected_status)
    assert_eq(calls, expected_calls)
  }
  println(
    "redis rate limit live: real Redis error reply honors Reject and Allow",
  )
}
