///|
fn validation_contract() -> @validation.JsonObjectContract raise {
  let fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
    { name: "state", kind: String, required: false, },
    { name: "priority", kind: Number, required: false, },
    { name: "tags", kind: Array, required: false, },
  ]
  let rules = Map([
    (
      "state",
      @validation.JsonFieldRule::String(
        @validation.JsonStringRule::new(one_of=["draft", "ready"]),
      ),
    ),
    (
      "priority",
      @validation.JsonFieldRule::Integer(
        @validation.JsonNumberRule::new(min=1.0, max=5.0, integer=true),
      ),
    ),
    (
      "tags",
      @validation.JsonFieldRule::Array(
        @validation.JsonArrayRule::new(
          min=1,
          max=2,
          items=@validation.JsonFieldRule::Kind(String),
        ),
      ),
    ),
  ])
  @validation.JsonObjectContract::new(fields[:], rules~)
}

///|
fn validation_request(content_type : String?, body : Bytes) -> @web.Request {
  let headers = @http.Headers::new()
  if content_type is Some(value) {
    headers.add("Content-Type", value)
  }
  @web.Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/items",
      version=@http.Http11,
      headers~,
      body~,
    ),
    [],
  )
}

///|
fn validation_app(require_content_type : Bool) -> @web.App raise {
  let contract = validation_contract()
  @web.App::new().try_post(
    "/items",
    req => {
      let value = req.validate_json(contract, require_content_type~)
      guard value is @json.Object(fields) &&
        fields.get("title") is Some(@json.String(title)) else {
        raise @web.HttpError::BadRequest("shape")
      }
      @web.Response::text(title)
    },
    json_limit=128L,
  )
}

///|
async test "Request::validate_json returns decoded values and maps contract failures to 422" {
  let app = validation_app(true) catch { _ => fail("contract") }
  let good = app.handle(
    validation_request(
      Some("Application/JSON; charset=utf-8"),
      @utf8.encode(
        "{\"title\":\"ok\",\"state\":\"ready\",\"priority\":3,\"tags\":[\"x\"]}",
      ),
    ),
  )
  assert_eq(good.inner().status().code, 200)
  assert_eq(good.inner().body().bytes_of(), b"ok")

  let bad = app.handle(
    validation_request(
      Some("application/json"),
      @utf8.encode("{\"state\":\"bad\",\"priority\":4.5,\"tags\":[]}"),
    ),
  )
  assert_eq(bad.inner().status().code, 422)
  assert_eq(bad.inner().headers().get("content-type"), Some("application/json"))
  let parsed = @json.parse(@utf8.decode_lossy(bad.inner().body().bytes_of())) catch {
    _ => fail("422 body is not JSON")
  }
  let expected : @json.Json = {
    "schema_version": 1,
    "errors": [
      { "path": "/title", "code": "missing", "args": {} },
      {
        "path": "/state",
        "code": "one_of",
        "args": { "allowed": ["draft", "ready"] },
      },
      {
        "path": "/priority",
        "code": "type",
        "args": { "expected": "integer", "actual": "number" },
      },
      { "path": "/tags", "code": "length", "args": { "min": 1, "max": 2 } },
    ],
  }
  assert_eq(parsed, expected)
}

///|
async test "Request::validate_json keeps 415, 400, 413, and 422 boundaries distinct" {
  let app = validation_app(true) catch { _ => fail("contract") }
  let wrong_type = app.handle(
    validation_request(Some("text/plain"), @utf8.encode("{bad")),
  )
  assert_eq(wrong_type.inner().status().code, 415)
  let missing_type = app.handle(validation_request(None, b"{}"))
  assert_eq(missing_type.inner().status().code, 415)

  let bad_json = app.handle(
    validation_request(Some("application/json"), b"{bad"),
  )
  assert_eq(bad_json.inner().status().code, 400)
  assert_eq(bad_json.inner().body().bytes_of(), b"body is not valid JSON")
  let bad_utf8 = app.handle(
    validation_request(Some("application/json"), b"\xff"),
  )
  assert_eq(bad_utf8.inner().status().code, 400)
  assert_eq(bad_utf8.inner().body().bytes_of(), b"body is not valid UTF-8")

  let oversized = app.handle(
    validation_request(
      Some("application/json"),
      @utf8.encode("{\"title\":\"" + "x".repeat(140) + "\"}"),
    ),
  )
  assert_eq(oversized.inner().status().code, 413)

  // A cleanly decoded value with no contract failure succeeds, while the same
  // value fails 422 when a rule is violated.
  let invalid_rule = app.handle(
    validation_request(
      Some("application/json"),
      @utf8.encode("{\"title\":\"ok\",\"priority\":9}"),
    ),
  )
  assert_eq(invalid_rule.inner().status().code, 422)
}

///|
async test "Request::validate_json accepts absent Content-Type unless required" {
  let app = validation_app(false) catch { _ => fail("contract") }
  let accepted = app.handle(
    validation_request(None, @utf8.encode("{\"title\":\"ok\"}")),
  )
  assert_eq(accepted.inner().status().code, 200)
  assert_eq(accepted.inner().body().bytes_of(), b"ok")
}

///|
async test "Request::validate_json checks exact decimal integrality" {
  let app = validation_app(true)
  for token in ["2.00", "20e-1"] {
    let body = @utf8.encode("{\"title\":\"ok\",\"priority\":" + token + "}")
    let reply = app.handle(validation_request(Some("application/json"), body))
    assert_eq(reply.inner().status().code, 200)
  }
  let reply = app.handle(
    validation_request(
      Some("application/json"),
      b"{\"title\":\"ok\",\"priority\":2.0000000000000001}",
    ),
  )
  assert_eq(reply.inner().status().code, 422)
}

///|
async test "shared JSON root rule validates an array and returns decoded values" {
  let rule = @validation.JsonFieldRule::Array(
    @validation.JsonArrayRule::new(
      min=1,
      max=2,
      items=@validation.JsonFieldRule::Object(validation_contract()),
    ),
  )
  let app = @web.App::new().try_post(
    "/items",
    req => {
      let body = req.validate_json_rule(rule, require_content_type=true)
      guard body is @json.Array(items) else { fail("expected array") }
      assert_eq(items.length(), 2)
      @web.Response::text("accepted")
    },
    json_limit=128L,
  )
  let good = app.handle(
    validation_request(
      Some("Application/JSON; charset=utf-8"),
      b"[{\"title\":\"one\",\"priority\":20e-1},{\"title\":\"two\",\"priority\":5}]",
    ),
  )
  assert_eq(good.inner().status().code, 200)
  assert_eq(good.inner().body().bytes_of(), b"accepted")
}

///|
async test "shared JSON root rule also validates a scalar" {
  let rule = @validation.JsonFieldRule::String(
    @validation.JsonStringRule::new(min=1, max=8),
  )
  let app = @web.App::new().try_post("/items", req => {
    let value = req.validate_json_rule(rule)
    guard value is @json.String(text) else { fail("expected string") }
    @web.Response::text(text)
  })
  let reply = app.handle(validation_request(None, b"\"Caf\\u00e9\""))
  assert_eq(reply.inner().status().code, 200)
  assert_eq(reply.inner().body().bytes_of(), @utf8.encode("Café"))
}
