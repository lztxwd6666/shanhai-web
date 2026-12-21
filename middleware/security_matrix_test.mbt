///|
fn matrix_request(verb : @http.Method, headers : @http.Headers) -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb~,
      target="/report",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
fn matrix_headers(pairs : Array[(String, String)]) -> @http.Headers {
  let headers = @http.Headers::new()
  for pair in pairs {
    headers.add(pair.0, pair.1)
  }
  headers
}

///|
async fn matrix_run(layer : @web.Layer, req : @web.Request) -> @web.Response {
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  (layer.func)(req, next)
}

///|
fn matrix_jwt(secret : String) -> String {
  let header = @base64.encode(
    @utf8.encode("{\"alg\":\"HS256\"}"),
    padding=false,
    url_safe=true,
  )
  let payload = @base64.encode(
    @utf8.encode("{\"sub\":\"alice\"}"),
    padding=false,
    url_safe=true,
  )
  let signing = header + "." + payload
  let signature = @base64.encode(
    @util.hmac_sha256(@utf8.encode(secret), @utf8.encode(signing)),
    padding=false,
    url_safe=true,
  )
  signing + "." + signature
}

///|
async test "bearer, async bearer, and JWT reject duplicate Authorization headers" {
  let fixed = bearer(config=BearerConfig::fixed(token="good"))
  let allowed = matrix_request(
    @http.Get,
    matrix_headers([("Authorization", "Bearer good")]),
  )
  assert_eq(matrix_run(fixed, allowed).inner().status().code, 200)
  let duplicate = matrix_request(
    @http.Get,
    matrix_headers([
      ("Authorization", "Bearer good"),
      ("Authorization", "Bearer good"),
    ]),
  )
  assert_eq(matrix_run(fixed, duplicate).inner().status().code, 401)

  let async_layer = bearer_async(verify=async fn(token) {
    @async.pause()
    if token == "good" {
      BearerVerification::Accepted("ada")
    } else {
      BearerVerification::Rejected
    }
  })
  assert_eq(matrix_run(async_layer, allowed).inner().status().code, 200)

  let jwt_layer = match jwt_hs256(secret="secret", now=fn() { 100L }) {
    Some(layer) => layer
    None => fail("jwt config")
  }
  let token = matrix_jwt("secret")
  let jwt_single = matrix_request(
    @http.Get,
    matrix_headers([("Authorization", "Bearer " + token)]),
  )
  assert_eq(matrix_run(jwt_layer, jwt_single).inner().status().code, 200)
  let jwt_duplicate = matrix_request(
    @http.Get,
    matrix_headers([
      ("Authorization", "Bearer " + token),
      ("Authorization", "Bearer " + token),
    ]),
  )
  assert_eq(matrix_run(jwt_layer, jwt_duplicate).inner().status().code, 401)
}

///|
async test "CSRF exempts safe methods and requires a matching token for mutations" {
  let layer = csrf(config=CsrfConfig::default())
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  for verb in [@http.Get, @http.Head, @http.Options, @http.Trace] {
    let req = matrix_request(verb, matrix_headers([]))
    let response = (layer.func)(req, next)
    assert_eq(response.inner().status().code, 200)
    assert_eq(response.cookies().length(), 1)
  }
  for verb in [@http.Post, @http.Put, @http.Patch, @http.Delete] {
    let missing = matrix_request(verb, matrix_headers([]))
    let rejected = (layer.func)(missing, next)
    assert_eq(rejected.inner().status().code, 403)
    assert_eq(rejected.inner().body().bytes_of(), b"csrf check failed")
    let matched = matrix_request(
      verb,
      matrix_headers([
        ("Cookie", "shanhai.csrf=token123"),
        ("X-CSRF-Token", "token123"),
      ]),
    )
    assert_eq((layer.func)(matched, next).inner().status().code, 200)
    let wrong = matrix_request(
      verb,
      matrix_headers([
        ("Cookie", "shanhai.csrf=token123"),
        ("X-CSRF-Token", "other"),
      ]),
    )
    assert_eq((layer.func)(wrong, next).inner().status().code, 403)
  }
}

///|
async test "default security headers include all strict values and plaintext omits HSTS" {
  let request = matrix_request(@http.Get, matrix_headers([]))
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  let defaults = (security_headers().func)(request, next)
  let headers = defaults.inner().headers()
  assert_eq(
    headers.get("content-security-policy"),
    Some(
      "default-src 'self'; frame-ancestors 'none'; base-uri 'self'; object-src 'none'",
    ),
  )
  assert_eq(
    headers.get("strict-transport-security"),
    Some("max-age=31536000; includeSubDomains"),
  )
  assert_eq(headers.get("x-content-type-options"), Some("nosniff"))
  assert_eq(headers.get("x-frame-options"), Some("DENY"))
  assert_eq(
    headers.get("referrer-policy"),
    Some("strict-origin-when-cross-origin"),
  )
  assert_eq(
    headers.get("permissions-policy"),
    Some("camera=(), microphone=(), geolocation=()"),
  )
  let plaintext = (security_headers(config=SecurityHeaders::plaintext()).func)(
    request, next,
  )
  assert_eq(plaintext.inner().headers().get("strict-transport-security"), None)
  assert_eq(
    plaintext.inner().headers().get("x-content-type-options"),
    Some("nosniff"),
  )
}
