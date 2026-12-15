///|
/// The rules a signup body must satisfy: `age` is required, and `name` is at
/// most ten characters. A rule is just a function; `filter_map` aggregates.
fn signup_rules() -> Array[(Map[String, @json.Json]) -> @validation.Violation?] {
  [
    body => @validation.required(["age"], body.get("age")),
    body => {
      match body.get("name") {
        Some(@json.Json::String(name)) =>
          @validation.string_length(["name"], name, max=10)
        _ => None
      }
    },
  ]
}

///|
/// A typed signup body. `FromJson` rejects a shape mismatch before any value
/// rule runs, which is the framework's `400` path.
#derive(@json.FromJson)
struct Signup {
  name : String
  age : Int32
}

///|
fn signup_request(target : String, body : String) -> Request {
  Request::new(
    @http.Request::new(
      verb=@http.Method::Post,
      target~,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=@utf8.encode(body),
    ),
    [],
  )
}

///|
fn signup_body(response : Response) -> String {
  @utf8.decode_lossy(@http.Body::bytes_of(response.inner().body()))
}

///|
/// An untyped body aggregates every rejection into one 422 envelope.
async test "validation_errors_return_one_structured_422" {
  let app = App::new()
  let app = app.post("/signup", req => {
    let body : Map[String, @json.Json] = req.json() catch {
      _ => return Response::text("bad body").status(400)
    }
    let errors = signup_rules().filter_map(fn(rule) { rule(body) })
    Response::json(@validation.errors_to_json(errors)).status(422)
  }) catch {
    _ => fail("route")
  }
  let res = app.handle(signup_request("/signup", "{\"name\":\"abcdefghijkl\"}"))
  assert_eq(res.inner().status().code, 422)
  assert_eq(res.inner().headers().get("content-type"), Some("application/json"))
  assert_eq(
    signup_body(res),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/age\",\"code\":\"missing\",\"args\":{}},{\"path\":\"/name\",\"code\":\"length\",\"args\":{\"max\":10}}]}",
  )
}

///|
/// Aggregation keeps declaration order: the missing field is reported before
/// the value rule that also failed.
test "missing_fields_aggregate_with_value_errors" {
  let body = Map([("name", @json.Json::string("abcdefghijkl"))])
  let errors = signup_rules().filter_map(fn(rule) { rule(body) })
  assert_eq(errors.length(), 2)
  assert_eq(errors[0].code, "missing")
  assert_eq(errors[0].path, ["age"])
  assert_eq(errors[1].code, "length")
  assert_eq(errors[1].path, ["name"])
}

///|
/// A typed DTO whose shape is valid can still fail a value rule, and that
/// failure is a 422 envelope rather than the framework's 400.
async test "typed_dto_value_rule_failure_is_422" {
  let app = App::new()
  let app = app.post("/typed-signup", req => {
    let typed : Signup = req.json() catch {
      _ => return Response::text("bad body").status(400)
    }
    let errors = [
      @validation.string_length(["name"], typed.name, max=10),
      @validation.int_range(["age"], typed.age.to_int64(), min=0L, max=120L),
    ].filter_map(error => error)
    if errors.is_empty() {
      return Response::text("ok")
    }
    Response::json(@validation.errors_to_json(errors)).status(422)
  }) catch {
    _ => fail("route")
  }
  let valid = app.handle(
    signup_request("/typed-signup", "{\"name\":\"123456789🌊\",\"age\":120}"),
  )
  assert_eq(valid.inner().status().code, 200)
  let wrong_shape = app.handle(
    signup_request("/typed-signup", "{\"name\":\"Ann\"}"),
  )
  assert_eq(wrong_shape.inner().status().code, 400)
  let invalid = app.handle(
    signup_request(
      "/typed-signup", "{\"name\":\"123456789🌊🌊\",\"age\":121}",
    ),
  )
  assert_eq(invalid.inner().status().code, 422)
  assert_eq(
    signup_body(invalid),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/name\",\"code\":\"length\",\"args\":{\"max\":10}},{\"path\":\"/age\",\"code\":\"range\",\"args\":{\"min\":0,\"max\":120}}]}",
  )
  let res = app.handle(
    signup_request("/typed-signup", "{\"name\":\"abcdefghijkl\",\"age\":30}"),
  )
  assert_eq(res.inner().status().code, 422)
  assert_eq(
    signup_body(res),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/name\",\"code\":\"length\",\"args\":{\"max\":10}}]}",
  )
}

///|
/// Malformed JSON is still the framework's single 400: it is not a decoded
/// value, so no rule and no envelope sees it.
async test "malformed_json_stays_400" {
  let req = signup_request("/signup", "{not json")
  let message = try {
    let _ : Map[String, @json.Json] = req.json()
    "no error"
  } catch {
    HttpError::BadRequest(msg) => msg
    _ => "wrong error variant"
  }
  assert_eq(message, "body is not valid JSON")
}

///|
/// A body whose shape does not match the typed DTO is a 400 too: the value
/// rule set only runs after decoding succeeds.
async test "typed_shape_mismatch_stays_400" {
  let req = signup_request("/signup", "{\"name\":\"abcdefghijkl\"}")
  let message = try {
    let _ : Signup = req.json()
    "no error"
  } catch {
    HttpError::BadRequest(msg) => msg
    _ => "wrong error variant"
  }
  assert_eq(message, "body does not match the expected shape")
}

///|
test "signup length treats a supplementary character as one JSON character" {
  let body = Map([
    ("name", @json.Json::string("123456789🌊")),
    ("age", @json.Json::number(25.0)),
  ])
  assert_eq(signup_rules().filter_map(rule => rule(body)), [])
}
