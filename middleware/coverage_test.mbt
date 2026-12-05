///|
async test "logger passes through" {
  let layer = logger(config=LoggerConfig::disabled())
  let h = @http.Headers::new()
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/x",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 200)
}

///|
async test "session middleware reads cookie" {
  let config = SessionConfig::new(secret=@utf8.encode("0123456789abcdef"))
  let cookie = sign_cookie(config, @utf8.encode("user=ada"))
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.sid=" + cookie)
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let layer = session(config~)
  let _ = (layer.func)(req, next)
  assert_eq(req.extensions().get("session"), Some("user=ada"))
}

///|
async test "session writes new cookie" {
  let config = SessionConfig::new(secret=@utf8.encode("0123456789abcdef"))
  let h = @http.Headers::new()
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", r => {
    r.extensions().set("session-new", "user=bob")
    @web.Response::text("ok")
  })
  let layer = session(config~)
  let res = (layer.func)(req, next)
  assert_eq(res.cookies().length(), 1)
  assert_true(res.cookies()[0].contains("HttpOnly"))
}

///|
test "cookie attributes" {
  let config = SessionConfig::new(secret=@utf8.encode("0123456789abcdef"))
  let text = make_cookie(config, "abc.def")
  assert_true(text.has_prefix("shanhai.sid=abc.def;"))
  assert_true(text.contains("SameSite=Lax"))
  assert_true(text.contains("Secure"))
}

///|
async test "compress skips small bodies" {
  let layer = compress()
  let h = @http.Headers::new()
  h.add("Accept-Encoding", "gzip")
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _r => @web.Response::text("tiny"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().headers().get("vary"), Some("Accept-Encoding"))
  assert_eq(res.inner().headers().get("content-encoding"), None)
}

///|
async test "compress gzips large bodies" {
  let layer = compress()
  let h = @http.Headers::new()
  h.add("Accept-Encoding", "gzip")
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let big = "x".repeat(4000)
  let next = @web.Service::new("ok", _r => @web.Response::text(big))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().headers().get("content-encoding"), Some("gzip"))
  match res.inner().body() {
    @http.Body::Bytes(b) => assert_true(b.length() < 4000)
    @http.Body::Empty => fail("expected compressed body")
  }
}

///|
async test "cors disallowed origin gets no header" {
  let layer = cors(config=@middleware.CorsConfig::none())
  let h = @http.Headers::new()
  h.add("Origin", "https://example.com")
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().headers().get("access-control-allow-origin"), None)
}
