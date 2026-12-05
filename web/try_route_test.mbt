///|
/// `try_route` must defer a bad pattern to `check()` rather than fail at the
/// call site, and `check()` must catch it before the server accepts traffic.

///|
async test "try_route defers a bad pattern" {
  let app = App::new()
  let app = app.try_route(@http.Method::Get, "no-leading-slash", _ => {
    Response::text("x")
  })
  assert_eq(app.invalid_patterns().length(), 1)
  let r = try {
    app.check()
    true
  } catch {
    _ => false
  }
  assert_false(r)
}

///|
async test "try_route accepts a good pattern" {
  let app = App::new()
  let app = app.try_route(@http.Method::Get, "/ok", _ => Response::text("x"))
  assert_eq(app.invalid_patterns().length(), 0)
  app.check() catch {
    _ => fail("check should pass")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Get,
        target="/ok",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 200)
}
