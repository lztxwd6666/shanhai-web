///|
/// Exercise framework paths that the routing tests do not reach.
async test "response constructors" {
  assert_eq(
    Response::html("<b>hi</b>").inner().headers().get("content-type"),
    Some("text/html; charset=utf-8"),
  )
  assert_eq(Response::bytes(b"x").inner().content_length(), Some(1))
  assert_eq(Response::json([1, 2, 3]).inner().status().code, 200)
}

///|
async test "response mutation" {
  let r = Response::text("a").header("X-A", "1").set_cookie("k=v")
  assert_eq(r.cookies().length(), 1)
  assert_eq(r.inner().headers().get("x-a"), Some("1"))
}

///|
async test "request accessors" {
  let h = @http.Headers::new()
  h.add("X-Test", "yes")
  let inner = @http.Request::new(
    verb=Post,
    target="/a/b?x=1&x=2",
    version=@http.Http11,
    headers=h,
    body=b"{}",
  )
  let req = Request::new(inner, [("id", "9")])
  assert_eq(req.query().get_all("x"), ["1", "2"])
  assert_eq(req.param("id"), Some("9"))
  assert_eq(req.params().length(), 1)
  assert_eq(req.body(), b"{}")
  assert_eq(req.query_string(), Some("x=1&x=2"))
  assert_eq(req.header("x-test"), Some("yes"))
  req.extensions().set("k", "v")
  assert_eq(req.extensions().get("k"), Some("v"))
}

///|
async test "path param typing" {
  let h = @http.Headers::new()
  let inner = @http.Request::new(
    verb=Get,
    target="/",
    version=@http.Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [("id", "42")])
  assert_eq(req.path_param("id"), "42")
  let r = Ok(req.path_param("missing")) catch {
    HttpError::BadRequest(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
async test "extractor trait" {
  let h = @http.Headers::new()
  let bytes_req = Request::new(
    @http.Request::new(
      verb=Post,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"hi",
    ),
    [],
  )
  let b : Bytes = extract(bytes_req)
  assert_eq(b, b"hi")
  let s : String = extract(bytes_req)
  assert_eq(s, "hi")
}

///|
async test "bad json body is 400" {
  let h = @http.Headers::new()
  let req = Request::new(
    @http.Request::new(
      verb=Post,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"{not json",
    ),
    [],
  )
  let ok = try {
    let parsed : Map[String, @json.Json] = req.json()
    ignore(parsed)
    true
  } catch {
    HttpError::BadRequest(_) => false
    _ => fail("wrong error")
  }
  assert_false(ok)
}

///|
async test "app fallback" {
  let app = App::new()
  let app = app.fallback(
    Service::new("fallback", _req => Response::text("fallback")),
  )
  let h = @http.Headers::new()
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/nowhere",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 200)
}

///|
/// A header-adding layer used to prove middleware runs on 404s.
fn stamp_layer() -> Layer {
  Layer::new("stamp", (req, next) => {
    let response = next.call_or_error(req)
    response.header("X-Stamp", "1")
  })
}

///|
/// Middleware must run for an unmatched path, not just for matched routes.
async test "middleware wraps 404 responses" {
  let app = App::new().wrap(stamp_layer())
  let req = Request::new(
    @http.Request::new(
      verb=@http.Method::Get,
      target="/missing",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 404)
  assert_eq(res.inner().headers().get("x-stamp"), Some("1"))
}

///|
/// A fallback service must be wrapped by the middleware stack too; skipping it
/// exposed a fallback that serves protected content.
async test "middleware wraps the fallback service" {
  let fallback = Service::new("spa", _ => Response::text("index"))
  let app = App::new().wrap(stamp_layer()).fallback(fallback)
  let req = Request::new(
    @http.Request::new(
      verb=@http.Method::Get,
      target="/client/route",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 200)
  assert_eq(res.inner().headers().get("x-stamp"), Some("1"))
}
