///|
/// An OPTIONS route the user registered is a normal route: its status, headers
/// and body must reach the client. Only the *automatic* answer (a path that has
/// routes but none for OPTIONS) is synthesized as 204.

///|
async test "an explicit OPTIONS route keeps its status and body" {
  let app = App::new()
  let app = app.route(@http.Method::Options, "/x", _ => {
    Response::new(200).header("X-Custom", "yes").header("Allow", "GET, OPTIONS")
  }) catch {
    _ => fail("route")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Options,
        target="/x",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 200)
  assert_eq(res.inner().headers().get("x-custom"), Some("yes"))
}

///|
async test "the automatic OPTIONS answer is still 204" {
  let app = App::new()
  let app = app.get("/y", _ => Response::text("g")) catch { _ => fail("route") }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Options,
        target="/y",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 204)
  let allow = res.inner().headers().get("allow").unwrap_or("")
  assert_true(allow.contains("GET"), msg=allow)
  assert_true(allow.contains("OPTIONS"), msg=allow)
}
