///|
/// A nested group must normalize its prefix the same way the top-level
/// `App::group` does. `outer.group("/v1/")` used to join into a pattern with a
/// doubled slash, which the compiler rejected: the route was silently recorded
/// as invalid and every route under the nested group became a 404.
async test "a nested group trims a trailing slash" {
  let base = App::new()
  let outer = base.group("/outer")
  let inner = outer.group("/v1/")
  let app = (inner.try_get("/ping", _ => Response::text("pong"))).done()
  assert_true(
    app.invalid_patterns().is_empty(),
    msg="a trailing slash in a nested prefix must not produce an invalid pattern",
  )
  let h = @http.Headers::new()
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/outer/v1/ping",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  assert_eq((app.handle(req)).inner().status().code, 200)
}

///|
/// A prefix without a leading slash, or one carrying a query, could never be a
/// path. `group()` aborts on these (a registration-time programming error), and
/// an abort cannot be caught in-process, so the predicate it shares is asserted
/// directly here.
test "a group prefix must be a path" {
  assert_false(is_valid_group_prefix("api"))
  assert_false(is_valid_group_prefix("/api?x=1"))
  assert_false(is_valid_group_prefix("/api#frag"))
  assert_true(is_valid_group_prefix("/api"))
  assert_true(is_valid_group_prefix(""))
}
