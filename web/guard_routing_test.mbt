///|
/// Guards must actually gate routing, not just exist as a trait.
async fn call(app : App, path : String, headers : @http.Headers) -> Response {
  app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Get,
        target=path,
        version=@http.Http11,
        headers~,
        body=b"",
      ),
      [],
    ),
  )
}

///|
async test "a failing guard makes the route invisible" {
  let app = App::new()
  let guarded : &Guard = HeaderGuard::new("X-Secret", value="s3")
  let app = app.route(
    @http.Method::Get,
    "/admin",
    _ => Response::text("admin"),
    guards=[guarded],
  ) catch {
    _ => fail("route")
  }
  let empty = @http.Headers::new()
  assert_eq(call(app, "/admin", empty).inner().status().code, 404)
  let ok = @http.Headers::new()
  ok.add("X-Secret", "s3")
  assert_eq(call(app, "/admin", ok).inner().status().code, 200)
}

///|
async test "a failing guard falls through to the next route" {
  let app = App::new()
  let guarded : &Guard = HeaderGuard::new("X-Api")
  let app = app.route(
    @http.Method::Get,
    "/data",
    _ => Response::text("guarded"),
    guards=[guarded],
  ) catch {
    _ => fail("route 1")
  }
  let app = app.route(@http.Method::Get, "/data", _ => Response::text("plain")) catch {
    _ => fail("route 2")
  }
  let empty = @http.Headers::new()
  // Without the header the guarded route is skipped and the plain one answers.
  let res = call(app, "/data", empty)
  assert_eq(res.inner().status().code, 200)
  assert_true(
    @utf8.decode_lossy(@http.Body::bytes_of(res.inner().body())) == "plain",
  )
}
