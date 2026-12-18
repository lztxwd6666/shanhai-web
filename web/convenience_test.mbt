///|
/// Shortcuts that every framework ships and that the audit flagged as missing.
async test "typed query accessor with default" {
  let h = @http.Headers::new()
  let inner = @http.Request::new(
    verb=@http.Method::Get,
    target="/?limit=25&flag=true",
    version=@http.Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [])
  assert_eq(req.query_or("limit", "10"), "25")
  assert_eq(req.query_or("missing", "10"), "10")
  assert_eq(req.query_int("limit").unwrap_or(0), 25)
  assert_eq(req.query_int("missing").unwrap_or(0), 0)
}

///|
async test "201 with Location" {
  let res = Response::created("/users/7")
  assert_eq(res.inner().status().code, 201)
  assert_eq(res.inner().headers().get("location"), Some("/users/7"))
  assert_eq(res.inner().headers().get("Content-Type"), None)
  assert_eq(res.inner().body().bytes_of(), b"")
}

///|
async test "204 and redirect helpers" {
  assert_eq(Response::no_content().inner().status().code, 204)
  let moved = Response::redirect("/new")
  assert_eq(moved.inner().status().code, 302)
  assert_eq(moved.inner().headers().get("location"), Some("/new"))
  let permanent = Response::permanent_redirect("/p")
  assert_eq(permanent.inner().status().code, 301)
}

///|
test "see other gives a POST response one retrieval location" {
  let location = "/receipts/7?view=compact&lang=zh"
  let wire = @web.Response::see_other(location).inner()
  let buffer = @buffer.Buffer()
  wire.write_head(buffer, @http.Http11, @http.Post)
  let bytes = buffer.to_bytes()
  assert_true(@utf8.decode(bytes).has_prefix("HTTP/1.1 303 See Other\r\n"))
  guard @http.parse_response_head(bytes) is Complete(head, consumed) else {
    fail("incomplete response head")
  }
  assert_eq(consumed, bytes.length())
  assert_eq(head.headers.get_all("Location"), [location])
  assert_eq(wire.wire_body(@http.Post), b"")
}

///|
test "created JSON includes its payload and one location" {
  let location = "/users/7?view=summary"
  let response = @web.Response::created_json({ "id": "7" }, location~).inner()
  assert_eq(response.status().code, 201)
  assert_eq(response.headers().get_all("Location"), [location])
  assert_eq(response.headers().get_all("Content-Type"), ["application/json"])
  assert_eq(response.body().bytes_of(), b"{\"id\":\"7\"}")
}
