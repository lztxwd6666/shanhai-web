///|
/// A framework-level response: the wire response plus the cookies to set.
pub struct Response {
  inner : @http.Response
  cookies : Array[String]
  /// A body produced after the head is written. Kept here rather than in the
  /// transport-independent `http.Response` so the wire type stays free of
  /// function values and the driver has nothing to look up.
  stream : (async (&BodySink) -> Unit)?
  /// The length of a streamed body, when the producer knows it.
  ///
  /// `None` means "unknown": the driver then frames the body with a chunked
  /// coding (or closes the connection). `Some(n)` lets the driver declare
  /// `Content-Length: n` without reading the body first, which is what a
  /// file server needs to answer a HEAD without buffering the file.
  ///
  /// This is the producer's declaration, not the size of an in-memory body.
  stream_length : Int64?
  trailers : ResponseTrailers?
  /// A connection takeover after the head is written: the handler that answers
  /// `101 Switching Protocols` (WebSocket) or `200` + `CONNECT` receives the
  /// raw byte stream and owns it until it returns.
  ///
  /// This is the one place a handler is allowed to leave the request/response
  /// model, and it exists because a WebSocket cannot be expressed as a body.
  upgrade : (async (&BodySink, async () -> Bytes?) -> Unit)?
}

///|
pub fn Response::wrap(inner : @http.Response) -> Response {
  {
    inner,
    cookies: [],
    stream: None,
    stream_length: None,
    trailers: None,
    upgrade: None,
  }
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
  { ..self, inner: acc, }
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
  { ..self, inner: self.inner.with_header(name, value), }
}

///|
/// Replace all field lines with the given name, including values queued by
/// set_cookie when replacing Set-Cookie. The producer and body are unchanged.
pub fn Response::replace_header(
  self : Response,
  name : String,
  value : String,
) -> Response {
  let headers = self.inner.headers().copy()
  headers.set(name, value)
  { ..self.clear_queued_header(name), inner: self.inner.with_headers(headers), }
}

///|
/// Remove all lines for a case-insensitive response field name. Keeps the
/// original response unchanged and preserves the body and unrelated metadata.
/// Removing Set-Cookie also removes values queued by set_cookie.
pub fn Response::remove_header(self : Response, name : StringView) -> Response {
  let self = self.clear_queued_header(name)
  if !self.inner.headers().contains(name) {
    return self
  }
  let headers = self.inner.headers().copy()
  ignore(headers.remove(name))
  { ..self, inner: self.inner.with_headers(headers), }
}

///|
/// Remove separately stored lines for a field being replaced or removed.
fn Response::clear_queued_header(
  self : Response,
  name : StringView,
) -> Response {
  if !self.cookies.is_empty() && @http.ascii_eq_ignore_case(name, "Set-Cookie") {
    { ..self, cookies: [], }
  } else {
    self
  }
}

///|
/// Add a `Set-Cookie` value.
pub fn Response::set_cookie(self : Response, cookie : String) -> Response {
  { ..self, cookies: self.cookies.copy()..push(cookie), }
}

///|
/// Merge the dimensions from every Vary field, preserving the spelling and
/// order of the first occurrence. A wildcard subsumes every named dimension.
pub fn Response::vary(self : Response, dimension : String) -> Response {
  let fields = self.inner.headers().get_all("Vary")
  // The common case is a single field name on a response with no Vary yet.
  if fields.is_empty() && @http.valid_field_name(dimension) {
    return self.header("Vary", dimension)
  }
  fields.push(dimension)
  let merged = merge_vary(fields)
  if merged.is_empty() || (fields.length() == 2 && fields[0] == merged) {
    return self
  }
  // Do not mutate a response another caller might reuse. Keeping the wire
  // response also preserves a custom status phrase and the original body.
  let headers = self.inner.headers().copy()
  headers.set("Vary", merged)
  { ..self, inner: self.inner.with_headers(headers), }
}

///|
fn merge_vary(fields : Array[String]) -> String {
  let names = []
  let seen : Map[String, Bool] = Map([])
  for field in fields {
    for part in field.split(",") {
      let name = @http.trim_field_ows(part)
      if name == "*" {
        return "*"
      }
      if name.is_empty() {
        continue
      }
      let key = @util.to_lower(name)
      if !seen.contains(key) {
        seen[key] = true
        names.push(name.to_owned())
      }
    }
  }
  names.join(", ")
}

///|
/// The expected byte length of the response body, when known.
///
/// For a streamed response, this is the declared length, or `None` if no
/// length was declared. It does not run the producer, so a HEAD response can
/// still report the length of the body a GET would return. The driver decides
/// whether to emit a `Content-Length` field.
pub fn Response::content_length(self : Response) -> Int64? {
  if self.is_streaming() {
    self.stream_length
  } else {
    self.inner.content_length()
  }
}

///|
/// `201 Created` with a `Location` header. The usual answer to a successful
/// `POST` that created a resource.
pub fn Response::created(location : String) -> Response {
  Response::wrap(@http.Response::builder(201).with_header("Location", location))
}

///|
/// `201 Created` with a JSON representation and its `Location`.
/// Use `Response::created` when the response should have no body.
pub fn[T : @json.ToJson] Response::created_json(
  value : T,
  location~ : String,
) -> Response {
  Response::json(value).status(201).header("Location", location)
}

///|
/// `204 No Content`. A successful response that has nothing to say.
pub fn Response::no_content() -> Response {
  Response::wrap(@http.Response::builder(204))
}

///|
/// `302 Found` with a `Location`.
pub fn Response::redirect(location : String) -> Response {
  Response::wrap(@http.Response::builder(302).with_header("Location", location))
}

///|
/// `303 See Other` with a `Location`. After a successful form POST, this
/// points the client to a result page it can retrieve without resubmitting.
pub fn Response::see_other(location : String) -> Response {
  Response::wrap(@http.Response::builder(303).with_header("Location", location))
}

///|
/// `301 Moved Permanently` with a `Location`.
pub fn Response::permanent_redirect(location : String) -> Response {
  Response::wrap(@http.Response::builder(301).with_header("Location", location))
}

///|
/// A response whose body is produced after the head is written.
///
/// The producer receives the server's sink and writes chunks to it. Without
/// `length` the server does not know how much the producer will write, so it
/// uses a chunked transfer coding (and closes the connection on HTTP/1.0).
/// This is what makes Server-Sent Events and chunked downloads real rather
/// than buffered.
///
/// `length` declares the exact number of bytes the producer will write. The
/// server then frames the body with `Content-Length` instead of a chunked
/// coding, which is what a `HEAD` request needs: it can report the length of
/// the body a `GET` would return without running the producer at all.
pub fn Response::stream(
  producer : async (&BodySink) -> Unit,
  length? : Int64,
) -> Response {
  {
    inner: @http.Response::builder(200),
    cookies: [],
    stream: Some(producer),
    stream_length: length,
    trailers: None,
    upgrade: None,
  }
}

///|
/// The declared length of a streamed body, in bytes.
///
/// `None` for a response that is not streaming and for a stream whose length
/// is unknown. Use this accessor for the producer's declaration alone, or
/// `Response::content_length` to also cover buffered responses.
pub fn Response::stream_length(self : Response) -> Int64? {
  self.stream_length
}

///|
/// Attach a connection takeover. The driver writes the head, then calls the
/// handler with a sink for raw bytes and a reader for peer bytes.
///
/// The handler owns the connection until it returns; the driver then closes it.
/// A WebSocket handler loops there, which is exactly what the protocol needs.
pub fn Response::upgrade(
  self : Response,
  handler : async (&BodySink, async () -> Bytes?) -> Unit,
) -> Response {
  { ..self, upgrade: Some(handler), }
}

///|
/// The takeover handler, if one was attached.
pub fn Response::take_upgrade(
  self : Response,
) -> (async (&BodySink, async () -> Bytes?) -> Unit)? {
  self.upgrade
}

///|
/// Whether this response has a streaming body.
pub fn Response::is_streaming(self : Response) -> Bool {
  self.stream is Some(_)
}

///|
/// The streaming producer, if any. The server takes it once.
pub fn Response::take_stream(self : Response) -> (async (&BodySink) -> Unit)? {
  self.stream
}

///|
/// Replace the streaming producer, keeping the head, cookies, and upgrade.
///
/// A middleware that has to observe or transform the body's lifetime (metrics
/// timing it, a future gzip that streams) wraps the producer here instead of
/// rebuilding the response, which would drop the stream and the upgrade.
pub fn Response::with_stream(
  self : Response,
  producer : async (&BodySink) -> Unit,
) -> Response {
  { ..self, stream: Some(producer), }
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
