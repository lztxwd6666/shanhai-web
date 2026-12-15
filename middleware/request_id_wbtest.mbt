///|
fn id_app(trust_incoming : Bool) -> @web.App raise {
  @web.App::new()
  .wrap(request_id(trust_incoming~))
  .get("/", req => {
    @web.Response::text(req.extensions().get(request_id_key).unwrap_or(""))
    .header("X-Request-Id", "from-handler")
    .header("X-Request-Id", "also-from-handler")
  })
}

///|
fn id_request(ids : Array[String]) -> @web.Request {
  let headers = @http.Headers::new()
  for id in ids {
    headers.add("X-Request-Id", id)
  }
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
async test "request ids are generated per request and replace handler response fields" {
  let app = id_app(false)
  let one = app.handle(id_request(["caller"]))
  let two = app.handle(id_request(["caller"]))
  let ids = one.inner().headers().get_all("X-Request-Id")
  guard ids is [id] else { fail("expected precisely one response request id") }
  assert_true(valid_request_id(id))
  assert_false(id == "caller")
  assert_eq(one.inner().body().bytes_of(), @utf8.encode(id))
  assert_false(two.inner().headers().get("X-Request-Id") == Some(id))
}

///|
async test "only a single bounded valid proxy id is accepted under opt-in" {
  let app = id_app(true)
  let trusted = app.handle(id_request(["gateway_10.2026-01"]))
  assert_eq(trusted.inner().headers().get_all("X-Request-Id"), [
    "gateway_10.2026-01",
  ])
  for bad in [["first", "second"], ["with spaces"], ["x".repeat(129)], [""]] {
    let response = app.handle(id_request(bad))
    let fields = response.inner().headers().get_all("X-Request-Id")
    guard fields is [id] else { fail("expected a single replacement id") }
    assert_true(valid_request_id(id))
    assert_false(bad.contains(id))
  }
}
