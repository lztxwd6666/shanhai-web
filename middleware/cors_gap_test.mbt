///|
/// CORS: with credentials, `Access-Control-Allow-Origin: *` is invalid, and
/// reflecting an arbitrary request Origin would let any site read
/// authenticated responses. The wildcard configuration must therefore grant
/// nothing until explicit origins are configured.

///|
fn cors_req(origin : String) -> @web.Request {
  let h = @http.Headers::new()
  h.add("Origin", origin)
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
}

///|
async fn run_cors(config : CorsConfig, req : @web.Request) -> @web.Response {
  let layer = cors(config~)
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  (layer.func)(req, next)
}

///|
async test "wildcard without credentials sends star" {
  let res = run_cors(CorsConfig::permissive(), cors_req("https://evil.example"))
  assert_eq(res.inner().headers().get("access-control-allow-origin"), Some("*"))
}

///|
async test "wildcard with credentials does not reflect an arbitrary origin" {
  let config = CorsConfig::permissive().credentials(true)
  let res = run_cors(config, cors_req("https://evil.example"))
  assert_eq(res.inner().headers().get("access-control-allow-origin"), None)
}

///|
async test "an explicit origin is still echoed with credentials" {
  let config = CorsConfig::none()
    .allow_origin("https://app.example")
    .credentials(true)
  let res = run_cors(config, cors_req("https://app.example"))
  assert_eq(
    res.inner().headers().get("access-control-allow-origin"),
    Some("https://app.example"),
  )
}

///|
async test "a non-listed origin gets no grant with credentials" {
  let config = CorsConfig::none()
    .allow_origin("https://app.example")
    .credentials(true)
  let res = run_cors(config, cors_req("https://evil.example"))
  assert_eq(res.inner().headers().get("access-control-allow-origin"), None)
}
