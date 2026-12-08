///|
/// A returned list is a snapshot. The invalid-pattern list feeds the server's
/// pre-start check; a caller that could empty it would turn a startup error
/// into a silent 404 at runtime.

///|
test "invalid_patterns returns a copy, not the internal array" {
  let app = App::new()
  let app = app.try_route(@http.Method::Get, "bad-pattern", _ => {
    Response::text("x")
  })
  let invalid = app.invalid_patterns()
  invalid.clear()
  assert_eq(app.invalid_patterns().length(), 1)
  // `check` still reports the registration error.
  let failed = try {
    app.check()
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}
