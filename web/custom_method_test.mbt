///|
/// Custom methods are distinct. All `Extension` methods share one hash bucket
/// (there are no finite keys for them), so the bucket must be filtered by verb
/// equality or one custom method would answer another.

///|
async fn custom_status(
  app : App,
  verb : @http.Method,
  target : String,
) -> Int32 {
  app
  .handle(
    Request::new(
      @http.Request::new(
        verb~,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  .inner()
  .status().code
}

///|
async test "one custom method does not answer another" {
  let app = App::new()
  let app = app.route(@http.Method::Extension("PURGE"), "/cache", _ => {
    Response::text("purged")
  }) catch {
    _ => fail("route")
  }
  assert_eq(custom_status(app, @http.Method::Extension("PURGE"), "/cache"), 200)
  assert_eq(custom_status(app, @http.Method::Extension("FOO"), "/cache"), 405)
}

///|
async test "custom methods do not collide on dynamic routes either" {
  let app = App::new()
  let app = app.route(@http.Method::Extension("PURGE"), "/cache/{key}", _ => {
    Response::text("purged")
  }) catch {
    _ => fail("route")
  }
  assert_eq(
    custom_status(app, @http.Method::Extension("PURGE"), "/cache/a"),
    200,
  )
  assert_eq(custom_status(app, @http.Method::Extension("FOO"), "/cache/a"), 405)
}
