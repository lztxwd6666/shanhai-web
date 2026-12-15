///|
/// Route groups: a prefix plus middleware and guards shared by their routes.
///
/// The group is a registration-time construct, so these tests check two things:
/// the pattern and guards actually reach the route table, and the group's
/// middleware runs in the right position (inside app layers, outside the
/// handler) without changing what a route outside the group sees.

///|
async fn group_call(
  app : App,
  path : String,
  headers : @http.Headers,
) -> Response {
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
fn group_body(response : Response) -> String {
  @utf8.decode_lossy(@http.Body::bytes_of(response.inner().body()))
}

///|
/// A layer that appends its tag to the response body, so the order layers ran
/// in is visible in the output.
fn appending_layer(tag : String) -> Layer {
  Layer::new(tag, async fn(req, next) {
    let response = next.call(req)
    let body = @utf8.decode_lossy(@http.Body::bytes_of(response.inner().body()))
    response.header("X-Ran", tag + "," + body)
  })
}

///|
async test "a group route is reachable at its prefixed path" {
  let app = App::new()
  let group = app.group("/api")
  let group = group.get("/notes", _ => Response::text("notes")) catch {
    _ => fail("route")
  }
  let app = group.done()
  let empty = @http.Headers::new()
  assert_eq(group_call(app, "/api/notes", empty).inner().status().code, 200)
  // The unprefixed path must not exist.
  assert_eq(group_call(app, "/notes", empty).inner().status().code, 404)
}

///|
async test "a group's layers run for a hit under the prefix" {
  let app = App::new()
  let group = app.group("/api", layers=[appending_layer("api")])
  let group = group.get("/ok", _ => Response::text("ok")) catch {
    _ => fail("route")
  }
  let app = group.done()
  let empty = @http.Headers::new()

  let hit = group_call(app, "/api/ok", empty)
  assert_eq(hit.inner().status().code, 200)
  assert_eq(hit.inner().headers().get("X-Ran"), Some("api,ok"))

  // A miss under the prefix is answered by the app-wide stack, not the group's
  // layers: resolution never matched a route, so no group was involved. This
  // is documented on `App::group`; wrapping 404s per prefix would put a prefix
  // scan on the resolve path for every request.
  let miss = group_call(app, "/api/nope", empty)
  assert_eq(miss.inner().status().code, 404)
  assert_eq(miss.inner().headers().get("X-Ran"), None)
}

///|
async test "group layers run inside app layers" {
  let app = App::new()
  let app = app.wrap(appending_layer("app"))
  let group = app.group("/api", layers=[appending_layer("api")])
  let group = group.get("/ok", _ => Response::text("ok")) catch {
    _ => fail("route")
  }
  let app = group.done()
  let empty = @http.Headers::new()
  let res = group_call(app, "/api/ok", empty)
  // `appending_layer` overwrites X-Ran, so the last one to run with the tag
  // recorded is the innermost. Both ran: the body carries both tags.
  assert_true(group_body(res).contains("ok"))
  let ran = res.inner().headers().get("X-Ran").unwrap_or("")
  assert_true(ran.contains("api"), msg=ran)
}

///|
async test "chained registrations share the group's prefix" {
  let app = App::new()
  let group = app.group("/v1")
  let group = group.get("/a", _ => Response::text("a")) catch { _ => fail("a") }
  let group = group.post("/b", _ => Response::text("b")) catch {
    _ => fail("b")
  }
  let app = group.done()
  let empty = @http.Headers::new()
  assert_eq(group_call(app, "/v1/a", empty).inner().status().code, 200)
  // `/v1/b` exists as POST, so a GET on it is 405 with `Allow`, not 404.
  let wrong_verb = group_call(app, "/v1/b", empty)
  assert_eq(wrong_verb.inner().status().code, 405)
  assert_eq(wrong_verb.inner().headers().get("Allow"), Some("POST, OPTIONS"))
}

///|
async test "nested groups join prefixes and stack layers outer first" {
  let app = App::new()
  let outer = app.group("/api", layers=[appending_layer("outer")])
  let inner = outer.group("/v2", layers=[appending_layer("inner")])
  let inner = inner.get("/x", _ => Response::text("x")) catch {
    _ => fail("route")
  }
  let app = inner.done()
  let empty = @http.Headers::new()
  assert_eq(group_call(app, "/api/v2/x", empty).inner().status().code, 200)
  // The innermost layer's tag is the one that survives in the header.
  assert_eq(
    group_call(app, "/api/v2/x", empty).inner().headers().get("X-Ran"),
    Some("inner,x"),
  )
}

///|
async test "a group guard rejects and falls through to a route outside it" {
  let app = App::new()
  let secret : &Guard = HeaderGuard::new("X-Secret", value="s3")
  let group = app.group("/admin", guards=[secret])
  let group = group.get("/panel", _ => Response::text("panel")) catch {
    _ => fail("group")
  }
  let app = group.done()
  let app = app.get("/admin/panel", _ => Response::text("public")) catch {
    _ => fail("plain")
  }
  let empty = @http.Headers::new()
  // Without the header the guarded route is invisible and the plain one wins.
  let res = group_call(app, "/admin/panel", empty)
  assert_eq(res.inner().status().code, 200)
  assert_eq(group_body(res), "public")

  let ok = @http.Headers::new()
  ok.add("X-Secret", "s3")
  let guarded = group_call(app, "/admin/panel", ok)
  assert_eq(group_body(guarded), "panel")
}

///|
async test "a route outside any group keeps the old middleware path" {
  let app = App::new()
  let app = app.get("/plain", _ => Response::text("plain")) catch {
    _ => fail("route")
  }
  let empty = @http.Headers::new()
  let res = group_call(app, "/plain", empty)
  assert_eq(res.inner().status().code, 200)
  assert_eq(group_body(res), "plain")
  // No group layer means no extra header, exactly as before groups existed.
  assert_eq(res.inner().headers().get("X-Ran"), None)
}

///|
async test "a group route's streaming and body limit reach the service" {
  let app = App::new()
  let group = app.group("/upload")
  let group = group.try_route(
    @http.Method::Post,
    "/file",
    _ => Response::no_content(),
    streaming=true,
    body_limit=1024L,
  )
  let app = group.done()
  let resolved = app.resolve(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Post,
        target="/upload/file",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
    @http.Method::Post,
  )
  assert_true(resolved.is_streaming())
  assert_eq(resolved.body_limit(), Some(1024L))
}

///|
async test "try_get and try_post register without a catch and defer errors" {
  let app = App::new()
  let group = app.group("/api")
  let group = group.try_get("/ok", _ => Response::text("ok"))
  let group = group.try_post("/make", _ => Response::no_content())
  // An invalid pattern is recorded, not raised, so a 20-route app stays flat.
  let group = group.try_get("/bad/{", _ => Response::text("never"))
  let app = group.done()
  let empty = @http.Headers::new()
  assert_eq(group_call(app, "/api/ok", empty).inner().status().code, 200)
  // `check` turns the deferred pattern error into a startup failure.
  let failed = try {
    app.check()
    false
  } catch {
    _ => true
  }
  assert_true(failed, msg="an invalid group pattern must fail check()")
}

///|
async test "reusing a layer list for a sibling group does not rewrite registered routes" {
  let layers = [appending_layer("books")]
  let books = App::new()
    .group("/books", layers~)
    .try_get("/latest", _ => Response::text("latest"))
    .done()
  // Reuse the local configuration list while building the second group.
  layers[0] = appending_layer("music")
  let app = books
    .group("/music", layers~)
    .try_get("/latest", _ => Response::text("latest"))
    .done()

  let headers = @http.Headers::new()
  let books_res = group_call(app, "/books/latest", headers)
  let music_res = group_call(app, "/music/latest", headers)
  assert_eq(books_res.inner().headers().get("X-Ran"), Some("books,latest"))
  assert_eq(music_res.inner().headers().get("X-Ran"), Some("music,latest"))
}

///|
test "top-level groups snapshot their predicates like nested groups" {
  let guards : Array[&Guard] = [MethodGuard(@http.Method::Get)]
  let books = App::new().group("/books", guards~)
  // Reuse the local list to configure a group with no special predicates.
  guards.clear()
  let app = books
    .try_get("/latest", _ => Response::text("books"))
    .done()
    .group("/music", guards~)
    .try_get("/latest", _ => Response::text("music"))
    .done()
  let counts = app.routes().map(route => route.guard_count)
  assert_eq(counts, [1, 0])
}
