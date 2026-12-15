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

///|
async test "OPTIONS * is a server ping, not a request for the root resource" {
  let app = App::new().wrap(stamp_layer())
  let ping = r2_request(app, Options, "*")
  assert_eq(ping.inner().status().code, 204)
  assert_eq(ping.inner().headers().get("X-Stamp"), Some("1"))
  assert_eq(ping.inner().headers().get("Allow"), None)
  let calls = @ref.Ref(0)
  let guard_root : &Guard = CountingAllowGuard::{ calls, }
  let app = app.try_route(Options, "/", _ => Response::text("root"), guards=[
    guard_root,
  ])
  assert_eq(status_for(app, Options, "*"), 204)
  assert_eq(calls.val, 0)
  assert_eq(status_for(app, Options, "/"), 200)
  assert_eq(calls.val, 1)
}

///|
async test "OPTIONS and 405 evaluate guards with the resource's route captures" {
  let owner : &Guard = OwnIdGuard::{ id: "7", }
  let app = App::new().try_get("/users/{id}", _ => Response::text("ok"), guards=[
    owner,
  ])
  for (verb, status) in [(@http.Options, 204), (@http.Post, 405)] {
    let response = r2_request(app, verb, "/users/7")
    assert_eq(response.inner().status().code, status)
    assert_eq(
      response.inner().headers().get("Allow"),
      Some("GET, HEAD, OPTIONS"),
    )
    assert_eq(status_for(app, verb, "/users/8"), 404)
  }
}
