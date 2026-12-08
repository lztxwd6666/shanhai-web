///|
/// RFC 9110 method semantics that the router must provide, not the application.
async fn request_for(verb : @http.Method, path : String) -> Response {
  let h = @http.Headers::new()
  let app = App::new()
  let app = app.get(path, _ => Response::text("hi")) catch {
    _ => fail("route")
  }
  app.handle(
    Request::new(
      @http.Request::new(
        verb~,
        target=path,
        version=@http.Http11,
        headers=h,
        body=b"",
      ),
      [],
    ),
  )
}

///|
async test "HEAD is answered by a GET route" {
  // RFC 9110 §9.3.2: a server MAY answer HEAD with the GET handler.
  let res = request_for(@http.Method::Head, "/x")
  assert_eq(res.inner().status().code, 200)
}

///|
async test "HEAD still carries the GET content-length on the wire" {
  // `Content-Length` is synthesized at serialization time, so it is asserted on
  // the encoded head rather than on `headers()`.
  let res = request_for(@http.Method::Head, "/x")
  let buf = @buffer.Buffer()
  res.inner().write_head(buf, @http.Http11, @http.Method::Head)
  assert_true(
    @utf8.decode_lossy(buf.to_bytes()).contains("Content-Length: 2\r\n"),
  )
}

///|
async test "HEAD on a POST-only route is 405" {
  let h = @http.Headers::new()
  let app = App::new()
  let app = app.post("/p", _ => Response::text("hi")) catch {
    _ => fail("route")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Head,
        target="/p",
        version=@http.Http11,
        headers=h,
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 405)
}

///|
async test "OPTIONS is answered automatically" {
  let res = request_for(@http.Method::Options, "/x")
  assert_eq(res.inner().status().code, 204)
  let allow = res.inner().headers().get("allow").unwrap_or("")
  assert_true(allow.contains("GET"))
  assert_true(allow.contains("OPTIONS"))
}

///|
async test "OPTIONS on an unknown path is 404" {
  let h = @http.Headers::new()
  let app = App::new()
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Options,
        target="/nope",
        version=@http.Http11,
        headers=h,
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 404)
}

///|
async test "405 advertises the allowed method" {
  let h = @http.Headers::new()
  let app = App::new()
  let app = app.get("/g", _ => Response::text("hi")) catch {
    _ => fail("route")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Delete,
        target="/g",
        version=@http.Http11,
        headers=h,
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 405)
  assert_eq(res.inner().headers().get("allow"), Some("GET, HEAD, OPTIONS"))
}

///|
async test "an explicit HEAD route wins over GET" {
  let h = @http.Headers::new()
  let app = App::new()
  let app = app.get("/x", _ => Response::text("from get")) catch {
    _ => fail("get")
  }
  let app = app.route(@http.Method::Head, "/x", _ => {
    Response::new(200).header("X-From", "head")
  }) catch {
    _ => fail("head")
  }
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Head,
        target="/x",
        version=@http.Http11,
        headers=h,
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(res.inner().status().code, 200)
  assert_eq(res.inner().headers().get("x-from"), Some("head"))
}
