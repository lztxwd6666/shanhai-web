///|
fn jwt_segment(bytes : Bytes) -> String {
  @base64.encode(bytes, padding=false, url_safe=true)
}

///|
fn make_jwt(header : String, payload : String, secret : String) -> String {
  let h = jwt_segment(@utf8.encode(header))
  let p = jwt_segment(@utf8.encode(payload))
  let signing = h + "." + p
  let signature = jwt_segment(
    @util.hmac_sha256(@utf8.encode(secret), @utf8.encode(signing)),
  )
  h + "." + p + "." + signature
}

///|
fn jwt_request(token : String) -> @web.Request {
  let headers = @http.Headers::new()
  headers.add("Authorization", "Bearer " + token)
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/report",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
async fn run_jwt(layer : @web.Layer, token : String?) -> (Int32, Bool, String?) {
  let mut handled = false
  let app = @web.App::new()
    .wrap(layer)
    .try_get("/report", _ => {
      handled = true
      @web.Response::text("ok")
    })
  let req = if token is Some(value) {
    jwt_request(value)
  } else {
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
  let response = app.handle(req).inner()
  let challenge = response.headers().get("WWW-Authenticate")
  (response.status().code, handled, challenge)
}

///|
async test "HS256 JWT accepts valid claims and rejects invalid tokens" {
  let secret = "top-secret"
  let header = "{\"alg\":\"HS256\",\"typ\":\"JWT\"}"
  let payload = "{\"sub\":\"alice\",\"iss\":\"issuer\",\"aud\":[\"x\",\"api\"],\"exp\":200,\"nbf\":90,\"iat\":95}"
  let valid = make_jwt(header, payload, secret)
  let layer_opt = jwt_hs256(secret~, issuer="issuer", audience="api", now=fn() {
    100L
  })
  let layer = if layer_opt is Some(layer) {
    layer
  } else {
    fail("valid config")
  }
  assert_eq(run_jwt(layer, Some(valid)).0, 200)
  let missing = run_jwt(layer, None)
  assert_eq(missing, (401, false, Some("Bearer")))
  for
    token in [
      make_jwt("{\"alg\":\"none\"}", payload, secret),
      make_jwt("{\"alg\":\"RS256\"}", payload, secret),
      make_jwt("{\"alg\":\"HS256\",\"crit\":[\"exp\"]}", payload, secret),
      make_jwt(header, "{\"iss\":\"issuer\",\"aud\":\"api\"}", secret),
      make_jwt(header, payload, "wrong-secret"),
      valid + "x",
      "not-a-token",
    ] {
    assert_eq(run_jwt(layer, Some(token)).0, 401, msg=token)
  }
  let array_aud = make_jwt(
    header, "{\"sub\":\"alice\",\"iss\":\"issuer\",\"aud\":[\"x\",\"api\"]}", secret,
  )
  assert_eq(run_jwt(layer, Some(array_aud)).0, 200)
}

///|
async test "HS256 claim policies vary one claim at a time with a fixed clock" {
  let secret = "fixture-secret"
  let header = "{\"alg\":\"HS256\"}"
  guard jwt_hs256(secret~, issuer="issuer", audience="api", leeway_s=2L, now=() => {
      100L
    })
    is Some(layer) else {
    fail("invalid fixture configuration")
  }
  let base : Map[String, @json.Json] = {
    "sub": "alice",
    "iss": "issuer",
    "aud": "api",
  }
  let accepted = (200, true, None)
  let rejected = (401, false, Some("Bearer"))
  let control = make_jwt(header, @json.Json::object(base).stringify(), secret)
  assert_eq(run_jwt(layer, Some(control)), accepted)
  let cases : Array[(String, @json.Json, Bool)] = [
    ("exp", 98, false),
    ("exp", 98.25, true),
    ("exp", "never", false),
    ("nbf", 102, true),
    ("nbf", 102.25, false),
    ("iat", 102, true),
    ("iat", 102.25, false),
    ("iss", "other", false),
    ("aud", "other", false),
  ]
  for (name, value, allow) in cases {
    let fields = base.copy()
    fields[name] = value
    let token = make_jwt(header, @json.Json::object(fields).stringify(), secret)
    assert_eq(
      run_jwt(layer, Some(token)),
      if allow {
        accepted
      } else {
        rejected
      },
      msg=name + "=" + value.stringify(),
    )
  }
}

///|
async test "HS256 JWT leeway and configuration validation" {
  let header = "{\"alg\":\"HS256\"}"
  let expired = make_jwt(header, "{\"sub\":\"alice\",\"exp\":99}", "s")
  let layer_opt = jwt_hs256(secret="s", leeway_s=2L, now=fn() { 100L })
  let layer = if layer_opt is Some(layer) {
    layer
  } else {
    fail("leeway config")
  }
  assert_eq(run_jwt(layer, Some(expired)).0, 200)
  assert_true(jwt_hs256(secret="") is None)
  assert_true(jwt_hs256(secret="s", leeway_s=-1L) is None)
  assert_true(jwt_hs256(secret="s", issuer="") is None)
  assert_true(jwt_hs256(secret="s", audience="") is None)
  assert_true(jwt_hs256(secret="s", key="") is None)
  assert_true(jwt_hs256(secret="s", claim="") is None)
}
