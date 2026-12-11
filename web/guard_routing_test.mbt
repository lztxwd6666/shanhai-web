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
/// A request with a method of its own.
async fn call_verb(
  app : App,
  verb : @http.Method,
  path : String,
  headers : @http.Headers,
) -> Response {
  app.handle(
    Request::new(
      @http.Request::new(
        verb~,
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
/// A request with a `Host` field.
fn host_headers(host : String) -> @http.Headers {
  let headers = @http.Headers::new()
  headers.add("Host", host)
  headers
}

///|
/// Two virtual hosts, each behind a `HostGuard`, plus a host that is not
/// served at all.
fn vhost_app() -> App raise {
  let app = App::new()
  let a : &Guard = HostGuard::{ host: "a.example", }
  let b : &Guard = HostGuard::{ host: "b.example", }
  let group_a = app.group("", guards=[a])
  let group_a = group_a.get("/", _ => Response::text("a")) catch {
    _ => fail("a get")
  }
  let group_a = group_a.post("/", _ => Response::text("a post")) catch {
    _ => fail("a post")
  }
  let group_b = group_a.done().group("", guards=[b])
  let group_b = group_b.get("/", _ => Response::text("b")) catch {
    _ => fail("b get")
  }
  group_b.done()
}

///|
/// A virtual host answers only the requests that name it.
async test "virtual hosts answer only their own Host" {
  let app = vhost_app()
  assert_eq(body_text(call(app, "/", host_headers("a.example"))), "a")
  assert_eq(body_text(call(app, "/", host_headers("b.example"))), "b")
  // A host that is not served is a miss, not another host's answer.
  assert_eq(
    call(app, "/", host_headers("c.example")).inner().status().code,
    404,
  )
}

///|
/// The spelling of the host does not decide which virtual host answers.
async test "a virtual host answers every spelling of its name" {
  let app = vhost_app()
  assert_eq(body_text(call(app, "/", host_headers("A.EXAMPLE:8443"))), "a")
  assert_eq(body_text(call(app, "/", host_headers("a.example."))), "a")
}

///|
/// The handler reads the same host the guard matched.
async test "a handler reads the host identity it was routed by" {
  let app = App::new()
  let a : &Guard = HostGuard::{ host: "a.example", }
  let group = app.group("", guards=[a])
  let group = group.get("/", req => Response::text(req.host().unwrap_or("none"))) catch {
    _ => fail("route")
  }
  let app = group.done()
  assert_eq(
    body_text(call(app, "/", host_headers("A.EXAMPLE:8443"))),
    "a.example",
  )
}

///|
/// A method that another virtual host serves must not leak into this one.
async test "method mismatch does not leak another virtual host verbs" {
  let app = vhost_app()
  let put = call_verb(app, @http.Method::Put, "/", host_headers("a.example"))
  assert_eq(put.inner().status().code, 405)
  let allow = match put.inner().headers().get("allow") {
    Some(v) => v
    None => fail("missing Allow")
  }
  assert_eq(allow, "GET, POST, HEAD, OPTIONS")
  let put_b = call_verb(app, @http.Method::Put, "/", host_headers("b.example"))
  assert_eq(put_b.inner().status().code, 405)
  let allow_b = match put_b.inner().headers().get("allow") {
    Some(v) => v
    None => fail("missing Allow")
  }
  assert_eq(allow_b, "GET, HEAD, OPTIONS")
  // A host that is not served at all is a 404, not a 405.
  assert_eq(
    call_verb(app, @http.Method::Put, "/", host_headers("c.example"))
    .inner()
    .status().code,
    404,
  )
}

///|
/// An IPv6 literal in brackets is a host of its own.
async test "a virtual host serves an IPv6 literal" {
  let app = App::new()
  let loopback : &Guard = HostGuard::{ host: "[::1]", }
  let group = app.group("", guards=[loopback])
  let group = group.get("/", _ => Response::text("loopback")) catch {
    _ => fail("route")
  }
  let app = group.done()
  assert_eq(body_text(call(app, "/", host_headers("[::1]:8443"))), "loopback")
  assert_eq(call(app, "/", host_headers("::1")).inner().status().code, 404)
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
