///|
/// A framework-level response: the wire response plus the cookies to set.
pub struct Response {
  inner : @http.Response
  cookies : Array[String]
}

///|
pub fn Response::wrap(inner : @http.Response) -> Response {
  { inner, cookies: [], }
}

///|
pub fn Response::new(status : Int32) -> Response {
  Response::wrap(@http.Response::builder(status))
}

///|
pub fn Response::text(body : StringView) -> Response {
  Response::wrap(
    @http.Response::builder(200)
    .with_text(body)
    .with_header("Content-Type", "text/plain; charset=utf-8"),
  )
}

///|
pub fn Response::html(body : StringView) -> Response {
  Response::wrap(
    @http.Response::builder(200)
    .with_text(body)
    .with_header("Content-Type", "text/html; charset=utf-8"),
  )
}

///|
pub fn Response::bytes(body : Bytes) -> Response {
  Response::wrap(@http.Response::builder(200).with_body(body))
}

///|
pub fn[T : @json.ToJson] Response::json(value : T) -> Response {
  Response::wrap(
    @http.Response::builder(200)
    .with_text(@json.to_json(value).stringify())
    .with_header("Content-Type", "application/json"),
  )
}

///|
/// Replace the status code, keeping headers and body.
pub fn Response::status(self : Response, code : Int32) -> Response {
  let inner = @http.Response::new(@http.Status::of(code))
  let acc = carry(inner, self.inner.headers(), self.inner.body())
  { inner: acc, cookies: self.cookies, }
}

///|
fn carry(
  start : @http.Response,
  headers : @http.Headers,
  body : @http.Body,
) -> @http.Response {
  let mut acc = start
  headers.each(fn(name, value) { acc = acc.with_header(name, value) })
  match body {
    @http.Body::Empty => acc
    @http.Body::Bytes(b) => acc.with_body(b)
  }
}

///|
/// Add a response header.
pub fn Response::header(
  self : Response,
  name : String,
  value : String,
) -> Response {
  { inner: self.inner.with_header(name, value), cookies: self.cookies, }
}

///|
/// Add a `Set-Cookie` value.
pub fn Response::set_cookie(self : Response, cookie : String) -> Response {
  { inner: self.inner, cookies: self.cookies.copy()..push(cookie), }
}

///|
pub fn Response::inner(self : Response) -> @http.Response {
  self.inner
}

///|
pub fn Response::cookies(self : Response) -> Array[String] {
  self.cookies
}

///|
/// Convert an error into a response: status plus a safe message body.
pub fn Response::from_error(error : HttpError) -> Response {
  let (code, message) = to_response(error)
  Response::text(message).status(code)
}

///|
test "text response" {
  let r = Response::text("hi")
  assert_eq(r.inner().status().code, 200)
  assert_eq(
    r.inner().headers().get("content-type"),
    Some("text/plain; charset=utf-8"),
  )
}

///|
test "json response" {
  let r = Response::json({ "ok": true })
  assert_eq(r.inner().headers().get("content-type"), Some("application/json"))
}

///|
test "error response" {
  let r = Response::from_error(NotFound("gone"))
  assert_eq(r.inner().status().code, 404)
}

///|
test "status keeps body and headers" {
  let r = Response::text("nope").status(418)
  assert_eq(r.inner().status().code, 418)
  assert_eq(
    r.inner().headers().get("content-type"),
    Some("text/plain; charset=utf-8"),
  )
}
