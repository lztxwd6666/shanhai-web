///|
/// Regression tests for canonical path matching
/// (docs/ROUTING-CANONICALIZATION.md). One resource has one name: a
/// percent-encoded spelling must select the same route, and a malformed target
/// must be a 400 rather than a silent 404 or a capture the handler cannot
/// trust.

///|
fn canon_headers() -> @http.Headers {
  @http.Headers::new()
}

///|
fn canon_req(verb : @http.Method, target : String) -> Request {
  Request::new(
    @http.Request::new(
      verb~,
      target~,
      version=@http.Http11,
      headers=canon_headers(),
      body=b"",
    ),
    [],
  )
}

///|
fn canon_body(res : Response) -> String {
  @utf8.decode_lossy(res.inner().body().bytes_of())
}

///|
async fn canon_get(app : App, target : String) -> Response {
  app.handle(canon_req(@http.Method::Get, target))
}

///|
/// One static route and one dynamic route; the encoded spelling of the static
/// resource must still resolve to the static route.
async test "encoded unreserved letters hit the static route" {
  let app = App::new()
  let app = app.get("/users/{id}", _ => Response::text("dynamic")) catch {
    _ => fail("route")
  }
  let app = app.get("/users/me", _ => Response::text("static")) catch {
    _ => fail("route")
  }
  assert_eq(canon_body(canon_get(app, "/users/%6De")), "static")
}

///|
struct CanonCountGuard {
  c : Ref[Int32]
}

///|
impl Guard for CanonCountGuard with fn check(self, _req) {
  self.c.val = self.c.val + 1
  true
}

///|
async test "encoded static prefix does not skip its guard" {
  let count : Ref[Int32] = Ref(0)
  let g : &Guard = CanonCountGuard::{ c: count, }
  let app = App::new()
  let app = app.route(
    @http.Method::Get,
    "/admin",
    _ => Response::text("admin"),
    guards=[g],
  ) catch {
    _ => fail("admin")
  }
  let app = app.route(@http.Method::Get, "/{page}", _ => Response::text("page")) catch {
    _ => fail("page")
  }
  // The encoded spelling names `/admin`, so the static route (and its guard)
  // must be consulted before the dynamic fallback. Without canonicalization the
  // raw spelling never reaches `/admin` and the guard never runs.
  ignore(canon_get(app, "/%61dmin"))
  assert_eq(count.val, 1)
}

///|
async test "non-ASCII static route matches its encoded target" {
  let app = App::new()
  let app = app.get("/café", _ => Response::text("static")) catch {
    _ => fail("route")
  }
  assert_eq(canon_body(canon_get(app, "/caf%C3%A9")), "static")
  // Raw UTF-8 in the target names the same resource.
  assert_eq(canon_body(canon_get(app, "/café")), "static")
}

///|
async test "space in a static route matches %20" {
  let app = App::new()
  let app = app.get("/a b", _ => Response::text("space")) catch {
    _ => fail("route")
  }
  assert_eq(canon_body(canon_get(app, "/a%20b")), "space")
}

///|
/// Every malformed target is a client error, not a 404.
async test "malformed percent escapes are 400" {
  let app = App::new()
  let app = app.get("/users/{id}", _ => Response::text("d")) catch {
    _ => fail("route")
  }
  for target in ["/users/%zz", "/users/%C3", "/users/%", "/users/%0"] {
    let res = canon_get(app, target)
    assert_eq(res.inner().status().code, 400, msg=target)
  }
}

///|
async test "control characters in captures are 400" {
  let app = App::new()
  let app = app.get("/users/{id}", _ => Response::text("d")) catch {
    _ => fail("route")
  }
  for target in ["/users/%00", "/users/%0d%0a", "/users/%7f", "/users/%1f"] {
    let res = canon_get(app, target)
    assert_eq(res.inner().status().code, 400, msg=target)
  }
}

///|
async test "encoded slash does not create a second segment" {
  let app = App::new()
  let app = app.get("/users/{id}", _ => Response::text("d")) catch {
    _ => fail("route")
  }
  let res = canon_get(app, "/users/a%2Fb")
  assert_eq(res.inner().status().code, 400)
}

///|
async test "catch-all may capture an encoded slash" {
  let app = App::new()
  let app = app.get("/files/{p:*}", req => {
    Response::text(req.param("p").unwrap_or("<none>"))
  }) catch {
    _ => fail("route")
  }
  assert_eq(canon_body(canon_get(app, "/files/a%2Fb")), "a/b")
}

///|
/// An escape is decoded exactly once: `%252F` is the text `%2F`, not a slash.
async test "captures decode exactly once" {
  let app = App::new()
  let app = app.get("/files/{p:*}", req => {
    Response::text(req.param("p").unwrap_or("<none>"))
  }) catch {
    _ => fail("catch")
  }
  let app = app.get("/users/{id}", req => {
    Response::text(req.param("id").unwrap_or("<none>"))
  }) catch {
    _ => fail("dyn")
  }
  assert_eq(canon_body(canon_get(app, "/files/%252F")), "%2F")
  assert_eq(canon_body(canon_get(app, "/users/%252e%252e")), "%2e%2e")
}

///|
async test "dot segments are rejected" {
  let app = App::new()
  let app = app.get("/a/{x}/b", _ => Response::text("d")) catch {
    _ => fail("route")
  }
  for target in ["/a/../b", "/a/%2e%2e/b", "/a/./b", "/a/%2e/b"] {
    let res = canon_get(app, target)
    assert_eq(res.inner().status().code, 400, msg=target)
  }
}

///|
/// Guards and middleware see the same canonical path the router matched.
async test "middleware sees the canonical path" {
  let captured : Ref[String] = Ref("")
  let capture = Layer::new("capture", (req, next) => {
    captured.val = req.path()
    next.call_or_error(req)
  })
  let app = App::new()
  let app = app.get("/users/{id}", _ => Response::text("d")) catch {
    _ => fail("route")
  }
  let app = app.wrap(capture)
  ignore(canon_get(app, "/users/%6De"))
  assert_eq(captured.val, "/users/me")
}

///|
/// Canonicalization must not change the documented shape rules.
async test "root and trailing slash are unchanged" {
  let app = App::new()
  let app = app.get("/", _ => Response::text("root")) catch {
    _ => fail("root")
  }
  let app = app.get("/a/", _ => Response::text("slash")) catch {
    _ => fail("slash")
  }
  assert_eq(canon_body(canon_get(app, "/")), "root")
  assert_eq(canon_body(canon_get(app, "/a/")), "slash")
  assert_eq(canon_get(app, "/a").inner().status().code, 404)
}

///|
/// An empty segment is kept, not collapsed: `/a//b` is not `/a/b`, and
/// `/a/` keeps the empty trailing segment that makes that route distinct.
async test "empty segments survive canonicalization" {
  let app = App::new()
  let app = app.get("/a/", _ => Response::text("trailing")) catch {
    _ => fail("trailing")
  }
  let app = app.get("/a/{x}", _ => Response::text("dynamic")) catch {
    _ => fail("dynamic")
  }
  // `/a//` has a third, empty segment; neither route has that shape.
  assert_eq(canon_get(app, "/a//").inner().status().code, 404)
  // The empty trailing segment of `/a/` is still there.
  assert_eq(canon_body(canon_get(app, "/a/")), "trailing")
  // An escaped spelling keeps the same shape.
  assert_eq(canon_get(app, "/a/%2F").inner().status().code, 400)
}

///|
async test "query is not part of routing" {
  let app = App::new()
  let app = app.get("/a/{x}", req => {
    Response::text(req.param("x").unwrap_or("<none>"))
  }) catch {
    _ => fail("route")
  }
  assert_eq(canon_body(canon_get(app, "/a/b?q=%2F")), "b")
}
