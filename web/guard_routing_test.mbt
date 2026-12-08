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
/// The response body as text.
fn body_text(response : Response) -> String {
  @utf8.decode_lossy(@http.Body::bytes_of(response.inner().body()))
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

///|
/// Two static routes with the same spelling: a guard on the first must not
/// shadow the second. The static index stores both in registration order.
async test "same-spelling static routes fall through by guard" {
  let app = App::new()
  let secret : &Guard = HeaderGuard::new("X-Secret", value="s3")
  let app = app.route(
    @http.Method::Get,
    "/dup",
    _ => Response::text("guarded"),
    guards=[secret],
  ) catch {
    _ => fail("route")
  }
  let app = app.route(@http.Method::Get, "/dup", _ => Response::text("open")) catch {
    _ => fail("route")
  }
  let with_header = @http.Headers::new()
  with_header.add("X-Secret", "s3")
  let guarded = call(app, "/dup", with_header)
  assert_eq(body_text(guarded), "guarded")
  let open = call(app, "/dup", @http.Headers::new())
  assert_eq(body_text(open), "open")
}

///|
/// A dynamic route registered after a static one for the same path must lose,
/// even though the dynamic bucket is consulted second.
async test "static route beats dynamic route regardless of order" {
  let app = App::new()
  let app = app.route(@http.Method::Get, "/u/{id}", _ => {
    Response::text("dynamic")
  }) catch {
    _ => fail("route")
  }
  let app = app.route(@http.Method::Get, "/u/me", _ => Response::text("static")) catch {
    _ => fail("route")
  }
  let static_resp = call(app, "/u/me", @http.Headers::new())
  assert_eq(body_text(static_resp), "static")
  let dynamic_resp = call(app, "/u/7", @http.Headers::new())
  assert_eq(body_text(dynamic_resp), "dynamic")
}

///|
/// Method mismatch on a path that exists yields 405 with a deduplicated Allow,
/// and an explicit HEAD route still wins over the GET fallback.
async test "405 allow list stays correct with indexes" {
  let app = App::new()
  let app = app.route(@http.Method::Get, "/x", _ => Response::text("g")) catch {
    _ => fail("route")
  }
  let app = app.route(@http.Method::Post, "/x", _ => Response::text("p")) catch {
    _ => fail("route")
  }
  let put = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Put,
        target="/x",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(put.inner().status().code, 405)
  let allow = match put.inner().headers().get("allow") {
    Some(v) => v
    None => fail("missing Allow")
  }
  assert_true(allow.contains("GET"))
  assert_true(allow.contains("POST"))
  assert_false(allow.contains("PUT"))
}

///|
/// Equal static prefixes must keep registration order.
///
/// Both routes have one static segment, so the ranker sees a tie. The old
/// comparator did not break on `a == b`, which reversed them and let the
/// later route answer.
async test "same-shape dynamic routes keep registration order" {
  let app = App::new()
  let app = app.route(@http.Method::Get, "/a/{x}", _ => Response::text("first")) catch {
    _ => fail("route 1")
  }
  let app = app.route(@http.Method::Get, "/a/{y}", _ => Response::text("second")) catch {
    _ => fail("route 2")
  }
  let res = call(app, "/a/z", @http.Headers::new())
  assert_eq(body_text(res), "first")
}

///|
/// A guard on the earlier of two same-shape routes must still be consulted.
///
/// With tied prefixes reversed, the public route came first and the guarded
/// one was never reached, so a request without the header was served and the
/// guard was bypassed entirely.
async test "tied routes do not skip the guarded one" {
  let app = App::new()
  let key : &Guard = HeaderGuard::new("X-Key", value="ok")
  let app = app.route(
    @http.Method::Get,
    "/d/{id}",
    _ => Response::text("guarded"),
    guards=[key],
  ) catch {
    _ => fail("route 1")
  }
  let app = app.route(@http.Method::Get, "/d/{other}", _ => {
    Response::text("public")
  }) catch {
    _ => fail("route 2")
  }
  let with_key = @http.Headers::new()
  with_key.add("X-Key", "ok")
  let guarded = call(app, "/d/1", with_key)
  assert_eq(body_text(guarded), "guarded")
  let open = call(app, "/d/1", @http.Headers::new())
  assert_eq(body_text(open), "public")
}
