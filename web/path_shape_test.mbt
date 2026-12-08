///|
/// The per-request shape count is only a filter; matching itself must still
/// decide. These tests pin the boundary cases the filter could get wrong.

///|
async fn shape_get(app : App, target : String) -> Response {
  app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Get,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
}

///|
fn shape_body(res : Response) -> String {
  @utf8.decode_lossy(res.inner().body().bytes_of())
}

///|
async test "different segment counts select different routes" {
  let app = App::new()
  let app = app.get("/a/{x}", _ => Response::text("two")) catch {
    _ => fail("two")
  }
  let app = app.get("/{a}/{b}/{c}", _ => Response::text("three")) catch {
    _ => fail("three")
  }
  assert_eq(shape_body(shape_get(app, "/a/1")), "two")
  assert_eq(shape_body(shape_get(app, "/a/1/2")), "three")
  assert_eq(shape_get(app, "/a").inner().status().code, 404)
}

///|
async test "a catch-all ignores the shape filter" {
  let app = App::new()
  let app = app.get("/files/{p:*}", req => {
    Response::text(req.param("p").unwrap_or("<none>"))
  }) catch {
    _ => fail("route")
  }
  assert_eq(shape_body(shape_get(app, "/files/a/b/c")), "a/b/c")
  assert_eq(shape_body(shape_get(app, "/files/")), "")
  // `/files` has one segment; a catch-all needs the path to reach its own
  // segment, so this stays a 404.
  assert_eq(shape_get(app, "/files").inner().status().code, 404)
}

///|
async test "405 detection respects the shape filter" {
  let app = App::new()
  let app = app.post("/p/{id}", _ => Response::text("p")) catch {
    _ => fail("route")
  }
  let res = shape_get(app, "/p/9")
  assert_eq(res.inner().status().code, 405)
  assert_eq(res.inner().headers().get("allow"), Some("POST, OPTIONS"))
  // A path with a different shape is a 404, not a 405.
  assert_eq(shape_get(app, "/p/9/extra").inner().status().code, 404)
}
