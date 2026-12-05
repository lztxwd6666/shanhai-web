///|
/// The documented contract: a handler may raise `HttpError` and the framework
/// answers with the matching status. These tests pin every variant.
async fn call_route(app : App, path : String) -> Response {
  app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Get,
        target=path,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
}

///|
async test "each error variant maps to its status" {
  let app = App::new()
  let app = app.get("/400", _ => raise HttpError::BadRequest("x")) catch {
    _ => fail("r1")
  }
  let app = app.get("/401", _ => raise HttpError::Unauthorized("x")) catch {
    _ => fail("r2")
  }
  let app = app.get("/403", _ => raise HttpError::Forbidden("x")) catch {
    _ => fail("r3")
  }
  let app = app.get("/404", _ => raise HttpError::NotFound("x")) catch {
    _ => fail("r4")
  }
  let app = app.get("/500", _ => raise HttpError::Internal("secret detail")) catch {
    _ => fail("r5")
  }
  assert_eq(call_route(app, "/400").inner().status().code, 400)
  assert_eq(call_route(app, "/401").inner().status().code, 401)
  assert_eq(call_route(app, "/403").inner().status().code, 403)
  assert_eq(call_route(app, "/404").inner().status().code, 404)
  let internal = call_route(app, "/500")
  assert_eq(internal.inner().status().code, 500)
  // Internal detail must never reach the client.
  assert_false(
    @utf8.decode_lossy(internal.inner().body().bytes_of()).contains(
      "secret detail",
    ),
  )
}

///|
async test "a non-HttpError becomes 500 without leaking its message" {
  let app = App::new()
  let app = app.get("/boom", _ => raise Failure("internal stack detail")) catch {
    _ => fail("route")
  }
  let res = call_route(app, "/boom")
  assert_eq(res.inner().status().code, 500)
  assert_false(
    @utf8.decode_lossy(res.inner().body().bytes_of()).contains("stack detail"),
  )
}
