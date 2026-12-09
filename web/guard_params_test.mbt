///|
/// A guard can read the route captures.
///
/// The guards used to run during `resolve`, before `with_params`, so a guard
/// that has to check "only the owner of this resource" could not read
/// `req.param("id")` — the handler could and the guard could not. That made a
/// per-resource authorization guard impossible to write.
struct OwnIdGuard {
  id : String
}

pub impl Guard for OwnIdGuard with fn check(self, req) {
  match req.param("id") {
    Some(v) => v == self.id
    None => false
  }
}

///|
async test "a guard sees the path captures" {
  let app = App::new()
  let owner : &Guard = OwnIdGuard::{ id: "7" }
  let app = app.try_get(
    "/users/{id}",
    _ => Response::text("ok"),
    guards=[owner],
  )
  let h = @http.Headers::new()
  let allowed = Request::new(
    @http.Request::new(
      verb=Get,
      target="/users/7",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  assert_eq(app.handle(allowed).inner().status().code, 200)
  // A different id is rejected by the guard, which falls through to 404.
  let denied = Request::new(
    @http.Request::new(
      verb=Get,
      target="/users/8",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  assert_eq(app.handle(denied).inner().status().code, 404)
}
