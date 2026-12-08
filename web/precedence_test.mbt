///|
/// Route resolution must follow actix-web precedence, not registration order:
/// a static pattern wins over a dynamic one even when the dynamic route was
/// registered first. This is the classic `/users/{id}` vs `/users/me` pair that
/// every auth system registers.
async fn get(app : App, path : String) -> Response {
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
async test "static route beats an earlier dynamic route" {
  let app = App::new()
  let app = app.get("/users/{id}", _ => Response::text("dynamic")) catch {
    _ => fail("route")
  }
  let app = app.get("/users/me", _ => Response::text("static")) catch {
    _ => fail("route")
  }
  assert_eq(body_of(get(app, "/users/me")), "static")
  assert_eq(body_of(get(app, "/users/42")), "dynamic")
}

///|
async test "dynamic routes rank by longest static prefix" {
  let app = App::new()
  // Registered in the "wrong" order: the broader one first.
  let app = app.get("/{a}/x", _ => Response::text("broad")) catch {
    _ => fail("route")
  }
  let app = app.get("/users/{id}", _ => Response::text("narrow")) catch {
    _ => fail("route")
  }
  // /users/x could match either; the longer static prefix wins.
  assert_eq(body_of(get(app, "/users/x")), "narrow")
  // /posts/x only matches the broad one.
  assert_eq(body_of(get(app, "/posts/x")), "broad")
}

///|
fn body_of(res : Response) -> String {
  @utf8.decode_lossy(res.inner().body().bytes_of())
}
