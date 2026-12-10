///|
/// The documented contract: a handler may raise `HttpError` and the framework
/// answers with the matching status. These tests pin every variant.
async fn call_route(app : App, path : String) -> Response {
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
async test "each error variant maps to its status" {
  let app = App::new()
  let app = app.get("/400", _ => raise HttpError::BadRequest("x")) catch {
    _ => fail("r1")
  }
  let app = app.get("/401", _ => raise HttpError::Unauthorized("x")) catch {
    _ => fail("r2")
  }
  let app = app.get("/403", _ => raise HttpError::Forbidden("x")) catch {
    _ => fail("r3")
  }
  let app = app.get("/404", _ => raise HttpError::NotFound("x")) catch {
    _ => fail("r4")
  }
  let app = app.get("/500", _ => raise HttpError::Internal("secret detail")) catch {
    _ => fail("r5")
  }
  assert_eq(call_route(app, "/400").inner().status().code, 400)
  assert_eq(call_route(app, "/401").inner().status().code, 401)
  assert_eq(call_route(app, "/403").inner().status().code, 403)
  assert_eq(call_route(app, "/404").inner().status().code, 404)
  let internal = call_route(app, "/500")
  assert_eq(internal.inner().status().code, 500)
  // Internal detail must never reach the client.
  assert_false(
    @utf8.decode_lossy(internal.inner().body().bytes_of()).contains(
      "secret detail",
    ),
  )
}

///|
async test "a non-HttpError becomes 500 without leaking its message" {
  let app = App::new()
  let app = app.get("/boom", _ => raise Failure("internal stack detail")) catch {
    _ => fail("route")
  }
  let res = call_route(app, "/boom")
  assert_eq(res.inner().status().code, 500)
  assert_false(
    @utf8.decode_lossy(res.inner().body().bytes_of()).contains("stack detail"),
  )
}

///|
/// A request the framework can hand to a service directly.
fn plain_request() -> Request {
  Request::new(
    @http.Request::new(
      verb=@http.Method::Get,
      target="/x",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
/// A service whose handler always fails with the given error.
fn failing_service(error : Error) -> Service {
  Service::new("boom", _ => raise error)
}

///|
/// The body of a response as text.
fn error_body_text(res : Response) -> String {
  @utf8.decode_lossy(res.inner().body().bytes_of())
}

///|
/// Every header of a response, as name/value pairs.
fn error_headers(res : Response) -> Array[(String, String)] {
  let out = []
  res.inner().headers().each((name, value) => out.push((name, value)))
  out
}

///|
/// Whether any header of the response names or carries the given text.
fn error_headers_mention(res : Response, needle : String) -> Bool {
  for pair in error_headers(res) {
    let (name, value) = pair
    if name.contains(needle) || value.contains(needle) {
      return true
    }
  }
  false
}

///|
async test "call_or_error records Internal detail in extensions" {
  let req = plain_request()
  let svc = failing_service(HttpError::Internal("secret detail"))
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 500)
  assert_eq(req.extensions().get(ERROR_DETAIL_KEY), Some("secret detail"))
}

///|
async test "call_or_error records Status 503 message in extensions" {
  let req = plain_request()
  let svc = failing_service(HttpError::Status(code=503, message="maintenance"))
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 503)
  // The message is the response body by contract; the log repeats it.
  assert_eq(error_body_text(res), "maintenance")
  assert_eq(req.extensions().get(ERROR_DETAIL_KEY), Some("maintenance"))
  // No header gained the message on the way out.
  assert_false(error_headers_mention(res, "maintenance"))
}

///|
async test "call_or_error writes no detail for 4xx" {
  let req = plain_request()
  let svc = failing_service(HttpError::Status(code=404, message="gone"))
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 404)
  assert_eq(error_body_text(res), "gone")
  assert_eq(req.extensions().get(ERROR_DETAIL_KEY), None)
  let req = plain_request()
  let svc = failing_service(HttpError::Forbidden("nope"))
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 403)
  assert_eq(error_body_text(res), "nope")
  assert_eq(req.extensions().get(ERROR_DETAIL_KEY), None)
}

///|
async test "call_or_error records Failure to_string" {
  let req = plain_request()
  let svc = failing_service(Failure("stack detail"))
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 500)
  assert_eq(
    req.extensions().get(ERROR_DETAIL_KEY),
    Some("Failure: stack detail"),
  )
  assert_false(error_body_text(res).contains("stack detail"))
}

///|
/// An error type without a `Show` impl: the log gets the type name, not the
/// payload. The payload was never safe to log in the first place.
suberror MyErr {
  Boom(String)
}

///|
async test "call_or_error records non-Show suberror type name without payload" {
  let req = plain_request()
  let svc = failing_service(MyErr::Boom("secret payload"))
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 500)
  match req.extensions().get(ERROR_DETAIL_KEY) {
    Some(detail) => {
      assert_true(detail.contains("Boom"))
      assert_false(detail.contains("secret payload"))
    }
    None => fail("no detail recorded")
  }
  assert_false(error_body_text(res).contains("secret payload"))
}

///|
async test "internal detail never reaches body or headers" {
  let req = plain_request()
  let svc = failing_service(HttpError::Internal("secret detail"))
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 500)
  assert_eq(error_body_text(res), "internal server error")
  assert_false(error_body_text(res).contains("secret detail"))
  assert_false(error_headers_mention(res, "secret detail"))
}

///|
/// An error type a mapper claims: the mapped error, not the original, is what
/// the log records.
suberror MappedBoom {
  Boom(String)
}

///|
async test "mapped error detail is the mapped HttpError" {
  register_error_mapper(fn(err) {
    match err {
      MappedBoom::Boom(_) => Some(HttpError::Internal("mapped detail"))
      _ => None
    }
  })
  let req = plain_request()
  let svc = failing_service(MappedBoom::Boom("original secret"))
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 500)
  assert_eq(req.extensions().get(ERROR_DETAIL_KEY), Some("mapped detail"))
  assert_false(error_body_text(res).contains("original secret"))
  assert_false(error_body_text(res).contains("mapped detail"))
  assert_false(error_headers_mention(res, "secret detail"))
  assert_false(error_headers_mention(res, "mapped detail"))
}

///|
test "ERROR_DETAIL_KEY literal is pinned" {
  assert_eq(ERROR_DETAIL_KEY, "error-detail")
}
