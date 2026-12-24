///|
/// Exercise the app entry point in both wrap orders. A cache key from the
/// handler, a CORS decision, and the response coding must all survive.
async test "gzip and CORS preserve each other's cache keys" {
  let origin = "https://app.example"
  let policy = CorsConfig::none().allow_origin(origin).credentials(true)
  let content = "hello".repeat(300)
  let base = @web.App::new().get("/", _ => {
    @web.Response::text(content)
    .header("Vary", "Accept-Language")
    .header("Vary", "X-Tenant")
    .set_cookie("lang=en")
  })
  for
    (app, expected) in [
      (
        base.wrap(compress()).wrap(cors(config=policy)),
        "Accept-Language, X-Tenant, Origin, Accept-Encoding",
      ),
      (
        base.wrap(cors(config=policy)).wrap(compress()),
        "Accept-Language, X-Tenant, Accept-Encoding, Origin",
      ),
    ] {
    let req = comp_req([("Origin", origin), ("Accept-Encoding", "gzip")])
    let res = app.handle(req)
    let headers = res.inner().headers()
    assert_eq(headers.get_all("Vary"), [expected])
    assert_eq(headers.get("Access-Control-Allow-Origin"), Some(origin))
    assert_eq(headers.get("Access-Control-Allow-Credentials"), Some("true"))
    assert_eq(headers.get("Content-Encoding"), Some("gzip"))
    assert_eq(res.cookies(), ["lang=en"])
    assert_eq(
      @gzip.decompress(res.inner().body().bytes_of()),
      @utf8.encode(content),
    )
    let buf = @buffer.Buffer()
    res.inner().write_head(buf, @http.Http11, @http.Get)
    let head = @utf8.decode(buf.to_bytes())
    assert_true(head.contains("\r\nVary: " + expected + "\r\n"))
  }
}

///|
async test "CORS varies even on requests without an Origin" {
  let config = CorsConfig::none()
    .allow_origin("https://app.example")
    .credentials(true)
  for req in [comp_req([]), cors_req("https://other.example")] {
    let res = run_cors(config, req)
    let headers = res.inner().headers()
    assert_eq(headers.get_all("Vary"), ["Origin"])
    assert_eq(headers.get("Access-Control-Allow-Origin"), None)
    assert_eq(headers.get("Access-Control-Allow-Credentials"), None)
  }
}

///|
async test "only an allowed preflight advertises credentials" {
  let origin = "https://app.example"
  let config = CorsConfig::none().allow_origin(origin).credentials(true)
  for supplied in [None, Some(origin), Some("https://other.example")] {
    let headers = @http.Headers::new()
    headers.add("Access-Control-Request-Method", "POST")
    if supplied is Some(value) {
      headers.add("Origin", value)
    }
    let req = @web.Request::new(
      @http.Request::new(
        verb=Options,
        target="/",
        version=Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    let res = run_cors(config, req)
    assert_eq(
      res.inner().status().code,
      if supplied is None {
        200
      } else {
        204
      },
    )
    let out = res.inner().headers()
    assert_eq(out.get("Vary"), Some("Origin"))
    if supplied == Some(origin) {
      assert_eq(out.get("Access-Control-Allow-Credentials"), Some("true"))
      assert_eq(out.get("Access-Control-Allow-Origin"), Some(origin))
    } else {
      assert_eq(out.get("Access-Control-Allow-Credentials"), None)
      assert_eq(out.get("Access-Control-Allow-Origin"), None)
    }
  }
}

///|
async test "gzip respects Vary star" {
  let res = run_compress(@web.Response::text(big_text()).header("Vary", "*"))
  assert_eq(res.inner().headers().get_all("Vary"), ["*"])
}

///|
async test "allowed response keeps one matching origin and credential grant" {
  let origin = "https://catalog.example"
  let config = CorsConfig::none().allow_origin(origin).credentials(true)
  let app = @web.App::new()
    .wrap(cors(config~))
    .try_get("/", _ => {
      @web.Response::text("catalog")
      .header("access-control-allow-origin", origin)
      .header("Access-Control-Allow-Credentials", "true")
      .header("Vary", "Accept-Language")
    })
  let reply = app.handle(cors_req(origin))
  let headers = reply.inner().headers()
  assert_eq(headers.get_all("Access-Control-Allow-Origin"), [origin])
  assert_eq(headers.get_all("Access-Control-Allow-Credentials"), ["true"])
  assert_eq(headers.get_all("Vary"), ["Accept-Language, Origin"])
}

///|
async test "CORS does not overwrite an existing different grant" {
  let origin = "https://catalog.example"
  let prior = "https://reader.example"
  let app = @web.App::new()
    .wrap(cors(config=CorsConfig::none().allow_origin(origin)))
    .try_get("/", _ => {
      @web.Response::text("catalog").header(
        "Access-Control-Allow-Origin", prior,
      )
    })
  let reply = app.handle(cors_req(origin))
  assert_eq(reply.inner().headers().get_all("Access-Control-Allow-Origin"), [
    prior, origin,
  ])
}
