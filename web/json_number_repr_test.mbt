///|
fn number_repr_request(payload : Bytes) -> Request {
  Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/entry",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=payload,
    ),
    [],
  )
}

///|
test "JSON extraction can retain original number spellings without changing defaults" {
  let req = number_repr_request(
    b"{\"entry\":{\"id\":9007199254740993,\"factor\":1.2300e-2}}",
  )
  guard req.json_value_with_number_repr() is @json.Object(fields) &&
    fields.get("entry") is Some(@json.Object(entry)) &&
    entry.get("id") is Some(@json.Number(_, repr=Some(id))) &&
    entry.get("factor") is Some(@json.Number(_, repr=Some(factor))) else {
    fail("missing original number text")
  }
  assert_eq(id, "9007199254740993")
  assert_eq(factor, "1.2300e-2")
  let original : @json.Json = req.json()
  assert_true(
    original is @json.Object(fields) &&
    fields.get("entry") is Some(@json.Object(entry)) &&
    entry.get("id") is Some(@json.Number(_, repr=Some("9007199254740993"))) &&
    entry.get("factor") is Some(@json.Number(_, repr=None)),
  )
}

///|
async test "ordinary app dispatch can read number text and still maps invalid JSON to 400" {
  let app = App::new().try_post("/entry", req => {
    guard req.json_value_with_number_repr() is @json.Object(fields) &&
      fields.get("factor") is Some(@json.Number(_, repr=Some(id))) else {
      raise HttpError::BadRequest("number text missing")
    }
    Response::text(id)
  })
  let ok = app.handle(number_repr_request(b"{\"factor\":1.2300e-2}"))
  assert_eq(ok.inner().status().code, 200)
  assert_eq(ok.inner().body().bytes_of(), b"1.2300e-2")
  let bad = app.handle(number_repr_request(b"{\"factor\":}"))
  assert_eq(bad.inner().status().code, 400)
  assert_eq(bad.inner().body().bytes_of(), b"body is not valid JSON")
}
