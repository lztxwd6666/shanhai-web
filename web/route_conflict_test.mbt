///|
/// Startup detection of route registrations that no request can ever select.
///
/// These are blackbox tests: they see only `App::check`'s public behavior. The
/// exact cover rules are pinned in `route_conflict_wbtest.mbt`, which can call
/// the private helpers directly.

///|
/// The `App::check` error text, or "" when the table is servable.
fn rc_error(app : App) -> String {
  try {
    app.check()
    ""
  } catch {
    HttpError::Internal(message) => message
    RouteError::BadPattern(pattern~) => "invalid route patterns: " + pattern
    _ => "unexpected error type"
  }
}

///|
fn rc_get(app : App, pattern : String, body : String) -> App raise {
  app.get(pattern, _ => Response::text(body)) catch {
    _ => fail("route \{pattern}")
  }
}

///|
async fn rc_body(app : App, verb : @http.Method, target : String) -> String {
  let response = app.handle(
    Request::new(
      @http.Request::new(
        verb~,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  @utf8.decode_lossy(response.inner().body().bytes_of())
}

///|
test "check rejects an unguarded duplicate static route" {
  let app = App::new()
  let app = rc_get(app, "/dup", "a")
  let app = rc_get(app, "/dup", "b")
  assert_eq(app.route_count(), 2)
  assert_eq(
    rc_error(app),
    "unreachable route registrations: GET /dup is unreachable: /dup (registered earlier, no guards) matches every request it would",
  )
}

///|
test "check rejects the encoded spelling of an earlier static path" {
  let app = App::new()
  let app = rc_get(app, "/café", "first")
  let app = rc_get(app, "/caf%C3%A9", "second")
  assert_eq(
    rc_error(app),
    "unreachable route registrations: GET /caf%C3%A9 is unreachable: /café (registered earlier, no guards) matches every request it would",
  )
}

///|
test "check rejects a same-shape dynamic duplicate" {
  let app = App::new()
  let app = rc_get(app, "/a/{x}", "first")
  let app = rc_get(app, "/a/{y}", "second")
  assert_eq(
    rc_error(app),
    "unreachable route registrations: GET /a/{y} is unreachable: /a/{x} (registered earlier, no guards) matches every request it would",
  )
}

///|
test "check rejects a catch-all shadowing a same-prefix dynamic route" {
  let app = App::new()
  let app = rc_get(app, "/f/{p:*}", "files")
  let app = rc_get(app, "/f/{x}", "one")
  assert_eq(
    rc_error(app),
    "unreachable route registrations: GET /f/{x} is unreachable: /f/{p:*} (registered earlier, no guards) matches every request it would",
  )
}

///|
/// The reverse order stays legal: the dynamic route serves one-segment paths
/// and the catch-all serves the rest.
test "check accepts the reverse catch-all order" {
  let app = App::new()
  let app = rc_get(app, "/f/{x}", "one")
  let app = rc_get(app, "/f/{p:*}", "files")
  assert_eq(rc_error(app), "")
}

///|
/// A static route is resolved before every dynamic route, so an earlier
/// catch-all cannot make it unreachable. Reporting it would be a false
/// positive.
async test "a static route registered after a catch-all stays reachable" {
  let app = App::new()
  let app = rc_get(app, "/f/{p:*}", "files")
  let app = rc_get(app, "/f/x", "static")
  assert_eq(rc_error(app), "")
  assert_eq(rc_body(app, @http.Method::Get, "/f/x"), "static")
}

///|
test "check accepts a guarded public fallback" {
  let app = App::new()
  let secret_guard : &Guard = HeaderGuard::new("X-Secret")
  let app = app.get("/data", _ => Response::text("guarded"), guards=[
    secret_guard,
  ]) catch {
    _ => fail("guarded route")
  }
  let app = rc_get(app, "/data", "plain")
  assert_eq(rc_error(app), "")
}

///|
test "an earlier unguarded route shadows a later guarded one" {
  let app = App::new()
  let app = rc_get(app, "/g", "plain")
  let secret_guard : &Guard = HeaderGuard::new("X-Secret")
  let app = app.get("/g", _ => Response::text("guarded"), guards=[secret_guard]) catch {
    _ => fail("guarded route")
  }
  assert_eq(
    rc_error(app),
    "unreachable route registrations: GET /g is unreachable: /g (registered earlier, no guards) matches every request it would",
  )
}

///|
/// A `HostGuard` is a non-empty guard list, so it can never be the shadower:
/// another virtual host may still reach the route registered after it. It can
/// itself be shadowed by an earlier unguarded registration, which answers every
/// host.
test "HostGuard never shadows but can be shadowed" {
  let host : &Guard = HostGuard::{ host: "example.com", }
  let guarded_first = App::new()
  let guarded_first = guarded_first.get("/v", _ => Response::text("host"), guards=[
    host,
  ]) catch {
    _ => fail("host route")
  }
  let guarded_first = rc_get(guarded_first, "/v", "plain")
  assert_eq(rc_error(guarded_first), "")
  let plain_first = App::new()
  let plain_first = rc_get(plain_first, "/v", "plain")
  let plain_first = plain_first.get("/v", _ => Response::text("host"), guards=[
    host,
  ]) catch {
    _ => fail("host route")
  }
  assert_eq(
    rc_error(plain_first),
    "unreachable route registrations: GET /v is unreachable: /v (registered earlier, no guards) matches every request it would",
  )
}

///|
/// Extension methods share one hash bucket but are distinct at resolution, so
/// the message must name both dead registrations and not merge them.
test "extensions are distinguished by verb in the message" {
  let app = App::new()
  let purge = @http.Method::Extension("PURGE")
  let propfind = @http.Method::Extension("PROPFIND")
  let app = app.route(purge, "/z", _ => Response::text("purge 1")) catch {
    _ => fail("purge 1")
  }
  let app = app.route(propfind, "/z", _ => Response::text("propfind 1")) catch {
    _ => fail("propfind 1")
  }
  let app = app.route(purge, "/z", _ => Response::text("purge 2")) catch {
    _ => fail("purge 2")
  }
  let app = app.route(propfind, "/z", _ => Response::text("propfind 2")) catch {
    _ => fail("propfind 2")
  }
  assert_eq(
    rc_error(app),
    "unreachable route registrations: PURGE /z is unreachable: /z (registered earlier, no guards) matches every request it would; PROPFIND /z is unreachable: /z (registered earlier, no guards) matches every request it would",
  )
}

///|
/// Distinct extension methods on one path are not duplicates of each other.
async test "distinct extension methods on one path reach their own handler" {
  let app = App::new()
  let purge = @http.Method::Extension("PURGE")
  let propfind = @http.Method::Extension("PROPFIND")
  let app = app.route(purge, "/z", _ => Response::text("purged")) catch {
    _ => fail("purge")
  }
  let app = app.route(propfind, "/z", _ => Response::text("listed")) catch {
    _ => fail("propfind")
  }
  assert_eq(rc_error(app), "")
  assert_eq(rc_body(app, purge, "/z"), "purged")
  assert_eq(rc_body(app, propfind, "/z"), "listed")
}

///|
test "unreachable messages follow registration order" {
  let app = App::new()
  let app = rc_get(app, "/a", "a1")
  let app = rc_get(app, "/b", "b1")
  let app = rc_get(app, "/b", "b2")
  let app = rc_get(app, "/a", "a2")
  assert_eq(
    rc_error(app),
    "unreachable route registrations: GET /b is unreachable: /b (registered earlier, no guards) matches every request it would; GET /a is unreachable: /a (registered earlier, no guards) matches every request it would",
  )
}

///|
test "invalid patterns are reported before unreachable routes" {
  let app = App::new()
  let app = app.try_get("/bad/{", _ => Response::text("bad"))
  let app = rc_get(app, "/dup", "a")
  let app = rc_get(app, "/dup", "b")
  assert_true(rc_error(app).has_prefix("invalid route patterns: /bad/{"))
}

///|
test "check accepts HEAD beside GET" {
  let app = App::new()
  let app = rc_get(app, "/x", "get")
  let app = app.route(@http.Method::Head, "/x", _ => Response::new(200)) catch {
    _ => fail("head")
  }
  assert_eq(rc_error(app), "")
}

///|
test "check reports unreachable routes registered through a group" {
  let app = App::new()
  let group = app.group("/api")
  let group = group.get("/x", _ => Response::text("a")) catch {
    _ => fail("group route 1")
  }
  let group = group.get("/x", _ => Response::text("b")) catch {
    _ => fail("group route 2")
  }
  assert_eq(
    rc_error(group.done()),
    "unreachable route registrations: GET /api/x is unreachable: /api/x (registered earlier, no guards) matches every request it would",
  )
}

///|
test "a servable table passes check" {
  let app = App::new()
  let app = rc_get(app, "/", "root")
  let app = rc_get(app, "/users/me", "me")
  let app = rc_get(app, "/users/{id}", "user")
  let app = rc_get(app, "/files/{path:*}", "files")
  assert_eq(rc_error(app), "")
}

///|
test "check detects a word constraint covering a later decimal route" {
  let word = "/items/{slug:\\w+}"
  let decimal = "/items/{id:\\d+}"
  let app = rc_get(rc_get(App::new(), word, "word"), decimal, "decimal")
  assert_eq(
    rc_error(app),
    "unreachable route registrations: GET " +
    decimal +
    " is unreachable: " +
    word +
    " (registered earlier, no guards) matches every request it would",
  )
  assert_eq(
    rc_error(rc_get(rc_get(App::new(), decimal, "decimal"), word, "word")),
    "",
  )
  let view : &Guard = HeaderGuard::new("X-View")
  let app = App::new().get(word, _ => Response::text("word"), guards=[view])
  assert_eq(rc_error(rc_get(app, decimal, "decimal")), "")
}

///|
async test "check detects a constraint covering a later nested literal" {
  let yearly = "/catalog/collections/{section}/archive/{year:\\d+}"
  let featured = "/catalog/collections/{section}/archive/2027"
  let shadowed = rc_get(
    rc_get(App::new(), yearly, "archive"),
    featured,
    "featured",
  )
  assert_eq(
    rc_body(
      shadowed,
      @http.Get,
      "/catalog/collections/new%20books/archive/2027",
    ),
    "archive",
  )
  assert_eq(
    rc_error(shadowed),
    "unreachable route registrations: GET " +
    featured +
    " is unreachable: " +
    yearly +
    " (registered earlier, no guards) matches every request it would",
  )

  let reachable = rc_get(
    rc_get(App::new(), featured, "featured"),
    yearly,
    "archive",
  ).name_route("featured", @http.Get, featured)
  assert_eq(rc_error(reachable), "")
  let path = reachable.url_for(
    "featured",
    params=Map([("section", "new books")]),
  )
  assert_eq(path, "/catalog/collections/new%20books/archive/2027")
  assert_eq(rc_body(reachable, @http.Get, path), "featured")
  assert_eq(
    rc_body(
      reachable,
      @http.Get,
      "/catalog/collections/new%20books/archive/2028",
    ),
    "archive",
  )
}

///|
async test "constraint shadow analysis leaves nonmatching nested literals reachable" {
  let app = rc_get(
    rc_get(App::new(), "/catalog/{section}/{id:\\d+}", "year"),
    "/catalog/{section}/overview",
    "overview",
  )
  assert_eq(rc_error(app), "")
  assert_eq(rc_body(app, @http.Get, "/catalog/books/overview"), "overview")
  assert_eq(rc_body(app, @http.Get, "/catalog/books/2027"), "year")
}
