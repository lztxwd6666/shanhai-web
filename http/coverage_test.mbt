///|
/// Accessor and error-path tests that the wire-format tests do not reach.
test "status accessors" {
  let s = Status::of(301)
  assert_true(s.is_redirect())
  assert_false(s.is_success())
  assert_eq(reason_of(100), "Continue")
  assert_eq(reason_of(418), "I'm a teapot")
  assert_eq(reason_of(511), "Network Authentication Required")
}

///|
test "header removal and iteration" {
  let h = Headers::new()
  h.add("A", "1")
  h.add("B", "2")
  h.add("a", "3")
  assert_eq(h.remove("A"), 2)
  assert_eq(h.length(), 1)
  assert_eq(h.get("b"), Some("2"))
  let seen = []
  h.each(fn(k, v) { seen.push(k + "=" + v) })
  assert_eq(seen, ["B=2"])
}

///|
test "header from array" {
  let h = Headers::from_array([("X", "1"), ("Y", "2")])
  assert_eq(h.get("x"), Some("1"))
  assert_eq(h.get("y"), Some("2"))
  assert_true(!h.is_empty())
}

///|
test "request with body" {
  let h = Headers::new()
  let r = Request::new(
    verb=Post,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let r2 = r.with_body(b"hello")
  assert_eq(r2.body(), b"hello")
  assert_eq(r.body(), b"")
}

///|
test "version text" {
  assert_eq(@http.Http10.text(), "HTTP/1.0")
  assert_eq(@http.Http11.text(), "HTTP/1.1")
}

///|
test "method token edge cases" {
  assert_true(is_token_char('!'))
  assert_false(is_token_char(' '))
  assert_false(is_token_char('/'))
  assert_true(is_token("X-Custom_1"))
  assert_eq(Method::parse("M-SEARCH"), Some(Extension("M-SEARCH")))
}

///|
test "response body accessors" {
  let empty = Response::builder(204)
  assert_eq(empty.content_length(), Some(0))
  match empty.body() {
    Empty => ()
    Bytes(_) => fail("expected empty")
  }
  let full = Response::builder(200).with_body(b"abc")
  assert_eq(full.content_length(), Some(3))
  match full.body() {
    Bytes(b) => assert_eq(b, b"abc")
    Empty => fail("expected bytes")
  }
}

///|
test "response header replacement" {
  let r = Response::builder(200).with_header("X", "1").with_header("X", "2")
  assert_eq(r.headers().get_all("x"), ["1", "2"])
}

///|
test "split list with spaces" {
  assert_eq(split_list(" a , b ,, c "), ["a", "b", "c"])
}

///|
test "encode reason overrides" {
  let r = Response::new(Status::new(299, "Custom"))
  let buf = @buffer.Buffer()
  r.write_head(buf, Http11, Get)
  assert_true(
    @utf8.decode_lossy(buf.to_bytes()).has_prefix("HTTP/1.1 299 Custom\r\n"),
  )
}
