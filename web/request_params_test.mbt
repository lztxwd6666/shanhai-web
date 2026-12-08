///|
/// Regression test: the accessor must not expose the request's internal array.

///|
fn request_with_params() -> Request {
  let inner = @http.Request::new(
    verb=@http.Method::Get,
    target="/u/42",
    version=@http.Http11,
    headers=@http.Headers::new(),
    body=b"",
  )
  Request::new(inner, [("id", "42")])
}

///|
test "param accepts a StringView slice of the key" {
  let req = request_with_params()
  let key = "xid"
  assert_eq(req.param(key[1:]), Some("42"))
  assert_eq(req.param("missing"), None)
}

///|
test "params returns a copy, not the internal array" {
  let req = request_with_params()
  let params = req.params()
  params.clear()
  params.push(("id", "forged"))
  // The request still holds its own captures.
  assert_eq(req.param("id"), Some("42"))
  assert_eq(req.params().length(), 1)
}
