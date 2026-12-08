///|
/// An `App` is a persistent value: registering a route returns a new one and
/// leaves every earlier value untouched. This pins that, because the index maps
/// used to be shared by reference, so two forks of one base routed each other's
/// paths while `route_count()` still reported their own registrations.
async test "registering on a fork does not leak into another fork" {
  let base = App::new()
  let a = base.try_get("/a", _ => Response::text("a"))
  let b = base.try_get("/b", _ => Response::text("b"))
  // Each fork knows only its own route.
  assert_eq(a.route_count(), 1)
  assert_eq(b.route_count(), 1)
  let h = @http.Headers::new()
  let on_b = Request::new(
    @http.Request::new(
      verb=Get,
      target="/b",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let status_b = a.handle(on_b).inner().status().code
  let on_a = Request::new(
    @http.Request::new(
      verb=Get,
      target="/a",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let status_a = b.handle(on_a).inner().status().code
  // `a` never registered /b, and `b` never registered /a.
  assert_eq(status_b, 404)
  assert_eq(status_a, 404)
}

///|
/// The base app must stay empty after both forks registered.
async test "the base app is unaffected by forks" {
  let base = App::new()
  let _a = base.try_get("/a", _ => Response::text("a"))
  let _b = base.try_get("/b", _ => Response::text("b"))
  assert_eq(base.route_count(), 0)
  let h = @http.Headers::new()
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/a",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  assert_eq(base.handle(req).inner().status().code, 404)
}

///|
/// Sibling group forks share the same base; neither may see the other's routes.
async test "sibling groups do not leak routes" {
  let base = App::new()
  let api = base.group("/api")
  let admin = base.group("/admin")
  let api_app = api.try_get("/notes", _ => Response::text("n")).done()
  let admin_app = admin.try_get("/panel", _ => Response::text("p")).done()
  let h = @http.Headers::new()
  let admin_path = Request::new(
    @http.Request::new(
      verb=Get,
      target="/admin/panel",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let api_path = Request::new(
    @http.Request::new(
      verb=Get,
      target="/api/notes",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  assert_eq(api_app.handle(admin_path).inner().status().code, 404)
  assert_eq(admin_app.handle(api_path).inner().status().code, 404)
}
