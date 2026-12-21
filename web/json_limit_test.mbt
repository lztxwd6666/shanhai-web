///|
fn json_test_body(total : Int32) -> Bytes {
  let bytes = FixedArray::make(total, b' ')
  if total > 0 {
    bytes[0] = b'"'
    bytes[total - 1] = b'"'
  }
  Bytes::from_array(bytes)
}

///|
fn json_post_request(target : String, body : Bytes) -> Request {
  Request::new(
    @http.Request::new(
      verb=@http.Post,
      target~,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body~,
    ),
    [],
  )
}

///|
async test "default JSON limit stays 2 MiB and rejects 2 MiB plus one" {
  let app = App::new().try_post("/default", req => {
    let _value : @json.Json = req.json()
    Response::text("ok")
  })
  let limit = 2 * 1024 * 1024
  let accepted = app.handle(
    json_post_request("/default", json_test_body(limit)),
  )
  assert_eq(accepted.inner().status().code, 200)
  assert_eq(accepted.inner().body().bytes_of(), b"ok")
  let rejected = app.handle(
    json_post_request("/default", json_test_body(limit + 1)),
  )
  assert_eq(rejected.inner().status().code, 413)
  assert_true(
    @utf8.decode_lossy(rejected.inner().body().bytes_of()).contains("2097152"),
  )
}

///|
async test "route json_limit isolates a larger JSON cap from default routes" {
  let observed = [0L]
  let app = App::new()
    .try_post(
      "/large",
      req => {
        observed[0] = req.json_limit().unwrap_or(0L)
        let _value : @json.Json = req.json()
        Response::text("large")
      },
      body_limit=8L * 1024L * 1024L,
      json_limit=4L * 1024L * 1024L,
    )
    .try_post("/default", req => {
      let _value : @json.Json = req.json()
      Response::text("default")
    })
  let accepted = app.handle(
    json_post_request("/large", json_test_body(3 * 1024 * 1024)),
  )
  assert_eq(accepted.inner().status().code, 200)
  assert_eq(observed[0], 4L * 1024L * 1024L)
  let rejected = app.handle(
    json_post_request("/large", json_test_body(4 * 1024 * 1024 + 1)),
  )
  assert_eq(rejected.inner().status().code, 413)
  let default_rejected = app.handle(
    json_post_request("/default", json_test_body(2 * 1024 * 1024 + 1)),
  )
  assert_eq(default_rejected.inner().status().code, 413)
  let details = app.route_details()
  assert_eq(details[0].json_limit, Some(4L * 1024L * 1024L))
  assert_eq(details[1].json_limit, None)
}

///|
async test "effective JSON cap is bounded by the route body cap" {
  let observed = [0L]
  let app = App::new().try_post(
    "/bounded",
    req => {
      observed[0] = req.json_limit().unwrap_or(0L)
      let _value : @json.Json = req.json()
      Response::text("ok")
    },
    body_limit=1024L * 1024L,
    json_limit=4L * 1024L * 1024L,
  )
  let rejected = app.handle(
    json_post_request("/bounded", json_test_body(1024 * 1024 + 1)),
  )
  assert_eq(rejected.inner().status().code, 413)
  assert_true(
    @utf8.decode_lossy(rejected.inner().body().bytes_of()).contains("1048576"),
  )
  let accepted = app.handle(
    json_post_request("/bounded", json_test_body(1024 * 1024)),
  )
  assert_eq(accepted.inner().status().code, 200)
  assert_eq(observed[0], 1024L * 1024L)
}

///|
async test "a smaller body cap bounds the default JSON limit too" {
  let app = App::new().try_post(
    "/small",
    req => {
      let _value : @json.Json = req.json()
      Response::text("ok")
    },
    body_limit=3L,
  )
  assert_eq(
    app.handle(json_post_request("/small", b"\"x\"")).inner().status().code,
    200,
  )
  assert_eq(
    app.handle(json_post_request("/small", b"\"xx\"")).inner().status().code,
    413,
  )
}

///|
async test "number-repr extraction shares the route JSON limit" {
  let app = App::new().try_post(
    "/entry",
    req => {
      ignore(req.json_value_with_number_repr())
      Response::text("ok")
    },
    json_limit=64L,
  )
  assert_eq(
    app.handle(json_post_request("/entry", b"{\"a\":1}")).inner().status().code,
    200,
  )
  let too_big = json_test_body(65)
  let response = app.handle(json_post_request("/entry", too_big))
  assert_eq(response.inner().status().code, 413)
  let marker = app.handle(json_post_request("/entry", b"{bad")).inner()
  assert_eq(marker.status().code, 400)
}

///|
async test "group routes carry json_limit to the service and request" {
  let observed = [0L]
  let app = App::new()
    .group("/api")
    .try_post(
      "/json",
      req => {
        observed[0] = req.json_limit().unwrap_or(0L)
        let _value : @json.Json = req.json()
        Response::text("ok")
      },
      json_limit=32L,
    )
    .done()
  assert_eq(app.route_details()[0].json_limit, Some(32L))
  let ok = app.handle(json_post_request("/api/json", json_test_body(32)))
  assert_eq(ok.inner().status().code, 200)
  assert_eq(observed[0], 32L)
  let rejected = app.handle(json_post_request("/api/json", json_test_body(33)))
  assert_eq(rejected.inner().status().code, 413)
}

///|
test "json limit predicate rejects non-positive and un-bufferable values" {
  assert_true(is_valid_json_limit(1L))
  assert_true(is_valid_json_limit(2147483647L))
  assert_false(is_valid_json_limit(0L))
  assert_false(is_valid_json_limit(-1L))
  assert_false(is_valid_json_limit(2147483648L))
}
