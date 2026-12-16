///|
async test "a reusable request chunk fixture supplies bounded upload reads" {
  let app = @web.App::new().try_post(
    "/upload",
    req => {
      guard req.body_stream() is Some(stream) else {
        return @web.Response::text("missing stream").status(400)
      }
      let parts = []
      while stream.read(max_len=2) is Some(part) {
        parts.push(@utf8.decode(part))
      }
      assert_eq(stream.read(max_len=2), None)
      @web.Response::json(parts)
    },
    streaming=true,
  )
  let input = [b"abc", b"", b"de"]
  let fixture = @testkit.TestRequest::new(@http.Post, "/upload").with_body_chunks(
    input[:],
  )
  input.clear()
  for _ in 0..<2 {
    let response = fixture.send(app)
    assert_eq(response.status(), 200)
    assert_eq(response.text(), "[\"ab\",\"c\",\"de\"]")
  }
  assert_eq(fixture.with_body_chunks([]).send(app).text(), "[]")
  assert_eq(fixture.with_body(b"abc").send(app).status(), 400)
}

///|
async test "buffered JSON and form helpers replace a request chunk fixture" {
  let app = @web.App::new().try_post("/input", req => {
    assert_true(req.body_stream() is None)
    @web.Response::bytes(req.body())
  })
  let stream = @testkit.TestRequest::new(@http.Post, "/input").with_body_chunks([
      b"old",
    ],
  )
  assert_eq(stream.with_body(b"plain").send(app).body(), b"plain")
  assert_eq(
    stream.with_json(@json.parse("{\"item\":3}")).send(app).body(),
    b"{\"item\":3}",
  )
  assert_eq(
    stream.with_form([("item", "hot tea")]).send(app).body(),
    b"item=hot%20tea",
  )
}
