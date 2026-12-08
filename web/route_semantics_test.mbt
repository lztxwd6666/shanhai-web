///|
/// Probe: two dynamic routes with the same static prefix must keep registration
/// order as the tie-breaker. `rank_routes` uses a strict `>` comparison, which
/// makes insertion sort unstable for equal keys and reverses them.
async test "equal-prefix dynamic routes keep registration order" {
  let app = App::new()
  let app = app.get("/a/{x}", _ => Response::text("first")) catch {
    _ => fail("r1")
  }
  let app = app.get("/a/{y}", _ => Response::text("second")) catch {
    _ => fail("r2")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Get,
        target="/a/z",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "first")
}

///|
/// Probe: a custom method must not be answered by another custom method's route.
async test "custom methods do not collide" {
  let app = App::new()
  let app = app.route(@http.Method::Extension("PURGE"), "/cache", _ => {
    Response::text("purged")
  }) catch {
    _ => fail("route")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Extension("FOO"),
        target="/cache",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 405)
}

///|
/// Probe: an explicitly registered OPTIONS handler must not be rewritten.
async test "explicit OPTIONS handler is honored" {
  let app = App::new()
  let app = app.route(@http.Method::Options, "/x", _ => {
    Response::new(200).header("Allow", "GET").header("X-Custom", "yes")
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
/// Probe: percent-encoding must not change which route answers. `%6D` is "m",
/// so `/users/%6De` is the same resource as `/users/me`; if the static route is
/// keyed on raw text the request falls through to the dynamic route instead.
async test "percent-encoded path does not bypass the static route" {
  let app = App::new()
  let app = app.get("/users/{id}", _ => Response::text("dynamic")) catch {
    _ => fail("dyn")
  }
  let app = app.get("/users/me", _ => Response::text("static")) catch {
    _ => fail("static")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Get,
        target="/users/%6De",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "static")
}

///|
/// Probe: 405 Allow must include the methods the server actually supports.
async test "405 Allow lists HEAD and OPTIONS" {
  let app = App::new()
  let app = app.get("/g", _ => Response::text("g")) catch { _ => fail("g") }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Delete,
        target="/g",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  let allow = res.inner().headers().get("allow").unwrap_or("")
  assert_true(allow.contains("HEAD"), msg=allow)
  assert_true(allow.contains("OPTIONS"), msg=allow)
}

///|
/// A single-segment capture must stay one segment: `%2F` decodes to `/`, which
/// the segment could not have contained literally, so the target is a 400.
async test "encoded slash inside a single-segment capture is rejected" {
  let app = App::new()
  let app = app.get("/users/{id}", req => {
    Response::text(req.param("id").unwrap_or("<none>"))
  }) catch {
    _ => fail("route")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Get,
        target="/users/a%2Fb",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 400)
}
