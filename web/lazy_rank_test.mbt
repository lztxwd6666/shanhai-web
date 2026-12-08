///|
/// Lazy dynamic ranking: registration only appends, and buckets are ranked once
/// before the first lookup. These tests pin the observable contracts:
/// precedence is still correct, and a route registered after a lookup still
/// participates.

///|
async fn lazy_get(app : App, target : String) -> Response {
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
fn lazy_body(res : Response) -> String {
  @utf8.decode_lossy(res.inner().body().bytes_of())
}

///|
async test "precedence holds after lazy ranking" {
  let app = App::new()
  let app = app.get("/{a}/x", _ => Response::text("broad")) catch {
    _ => fail("broad")
  }
  let app = app.get("/users/{id}", _ => Response::text("narrow")) catch {
    _ => fail("narrow")
  }
  assert_eq(lazy_body(lazy_get(app, "/users/x")), "narrow")
  assert_eq(lazy_body(lazy_get(app, "/posts/x")), "broad")
}

///|
async test "registration after a lookup is still routable" {
  let app = App::new()
  let app = app.get("/{a}/x", _ => Response::text("broad")) catch {
    _ => fail("broad")
  }
  // Force a lookup (and therefore a ranking pass) before the second route.
  assert_eq(lazy_body(lazy_get(app, "/p/x")), "broad")
  let app = app.get("/users/{id}", _ => Response::text("narrow")) catch {
    _ => fail("narrow")
  }
  // The new route outranks the broad one, so the bucket must be re-ranked.
  assert_eq(lazy_body(lazy_get(app, "/users/x")), "narrow")
}

///|
async test "check ranks without serving" {
  let app = App::new()
  let app = app.get("/{a}/x", _ => Response::text("broad")) catch {
    _ => fail("broad")
  }
  let app = app.get("/users/{id}", _ => Response::text("narrow")) catch {
    _ => fail("narrow")
  }
  app.check() catch {
    _ => fail("check")
  }
  // No request has been served yet; the first one must still be correct.
  assert_eq(lazy_body(lazy_get(app, "/users/x")), "narrow")
}
