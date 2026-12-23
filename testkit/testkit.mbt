///|
/// Reusable in-process request fixture. Set Host and other headers explicitly
/// when they are part of the test.
pub struct TestRequest {
  verb : @http.Method
  target : String
  headers : @http.Headers
  body : Bytes
  priv body_chunks : Array[Bytes]?
}

///|
pub fn TestRequest::new(verb : @http.Method, target : String) -> TestRequest {
  { verb, target, headers: @http.Headers::new(), body: b"", body_chunks: None, }
}

///|
/// Replace all values for this field on a copy of the fixture.
pub fn TestRequest::with_header(
  self : TestRequest,
  name : String,
  value : String,
) -> TestRequest {
  let headers = self.headers.copy()
  headers.set(name, value)
  { ..self, headers, }
}

///|
/// Append a separate field line on a copy of the fixture.
pub fn TestRequest::with_header_line(
  self : TestRequest,
  name : String,
  value : String,
) -> TestRequest {
  let headers = self.headers.copy()
  headers.add(name, value)
  { ..self, headers, }
}

///|
pub fn TestRequest::with_body(self : TestRequest, body : Bytes) -> TestRequest {
  { ..self, body, body_chunks: None, }
}

///|
/// Replace the request body with an explicit in-process stream. The chunk
/// list is copied and each send starts at the beginning. Empty chunks are
/// skipped; an empty list still attaches a stream that is at EOF.
/// This does not emulate transport framing or enforce driver request limits.
pub fn TestRequest::with_body_chunks(
  self : TestRequest,
  chunks : ArrayView[Bytes],
) -> TestRequest {
  { ..self, body: b"", body_chunks: Some(chunks.to_owned()), }
}

///|
fn fixture_payload(chunks : Array[Bytes]) -> @web.Payload {
  let mut index = 0
  let mut offset = 0
  @web.Payload::new(read=fn(max_len) {
    while index < chunks.length() && offset == chunks[index].length() {
      index += 1
      offset = 0
    }
    if index == chunks.length() {
      return None
    }
    let chunk = chunks[index]
    let count = max_len.max(0).min(chunk.length() - offset)
    let end = offset + count
    let part = chunk[offset:end].to_owned()
    offset = end
    Some(part)
  })
}

///|
pub fn TestRequest::with_json(self : TestRequest, value : Json) -> TestRequest {
  self
  .with_header("Content-Type", "application/json")
  .with_body(@utf8.encode(value.stringify()))
}

///|
/// Append one decoded query field to a copy of the fixture.
/// Existing query text and repeated field order are preserved.
pub fn TestRequest::with_query_param(
  self : TestRequest,
  name : StringView,
  value : StringView,
) -> TestRequest {
  let end = self.target.find("#").unwrap_or(self.target.length())
  let target = self.target[:end]
  let separator = match target.find("?") {
    None => "?"
    Some(start) if start + 1 == target.length() || target.has_suffix("&") => ""
    Some(_) => "&"
  }
  let pair = @http.percent_encode_query(name) +
    "=" +
    @http.percent_encode_query(value)
  {
    ..self,
    target: target.to_owned() + separator + pair + self.target[end:].to_owned(),
  }
}

///|
/// Replace the fixture body with URL-encoded form fields and set its content
/// type. Supply decoded pairs; repeated fields retain their input order.
pub fn TestRequest::with_form(
  self : TestRequest,
  fields : ArrayView[(String, String)],
) -> TestRequest {
  let parts = []
  for field in fields {
    let (name, value) = field
    parts.push(
      @http.percent_encode_query(name) + "=" + @http.percent_encode_query(value),
    )
  }
  self
  .with_header("Content-Type", "application/x-www-form-urlencoded")
  .with_body(@utf8.encode(parts.join("&")))
}

///|
/// The application's response as observed in-process. The framework does not
/// synthesize wire headers (Date, transfer framing) during this test.
pub struct TestResponse {
  status : Int32
  headers : @http.Headers
  bytes : Bytes
  priv representation_length : Int64?
}

///|
pub fn TestResponse::status(self : TestResponse) -> Int32 {
  self.status
}

///|
pub fn TestResponse::header(self : TestResponse, name : StringView) -> String? {
  self.headers.get(name)
}

///|
pub fn TestResponse::header_values(
  self : TestResponse,
  name : StringView,
) -> Array[String] {
  self.headers.get_all(name)
}

///|
/// Representation length reported by the application, not the captured body
/// size or a synthesized wire header. This can be known on HEAD, and is None
/// for an unsized stream.
pub fn TestResponse::content_length(self : TestResponse) -> Int64? {
  self.representation_length
}

///|
pub fn TestResponse::body(self : TestResponse) -> Bytes {
  self.bytes
}

///|
/// Decode the body strictly, rather than replacing invalid UTF-8.
pub fn TestResponse::text(self : TestResponse) -> String raise {
  @utf8.decode(self.bytes)
}

///|
pub fn TestResponse::json(self : TestResponse) -> Json raise {
  @json.parse(self.text())
}

///|
#derive(Debug)
pub(all) suberror TestError {
  InvalidLimits
  ResponseTooLarge(Int32)
  DeclaredLengthMismatch(Int64, Int32)
  WriteAfterEnd
  UnsupportedUpgrade
  InvalidCookie
}

///|
struct Capture {
  buffer : @buffer.Buffer
  limit : Int32
  mut ended : Bool
  /// A producer may catch a sink error to clean up; don't return its partial body.
  mut failure : TestError?
}

///|
pub impl @web.BodySink for Capture with fn write(self, data) {
  if self.failure is Some(error) {
    raise error
  }
  let failure = if self.ended {
    Some(TestError::WriteAfterEnd)
  } else if data.length() > self.limit - self.buffer.length() {
    Some(TestError::ResponseTooLarge(self.limit))
  } else {
    None
  }
  if failure is Some(error) {
    self.failure = failure
    raise error
  }
  self.buffer.write_bytesview(data)
}

///|
pub impl @web.BodySink for Capture with fn end(self) {
  self.ended = true
}

///|
/// Application code can handle the cancellation signal to finish cleanup.
/// Re-enter cancellation rather than treating its return as a ready response.
/// On the successful path there is no extra scheduler yield.
async fn propagate_cancellation() -> Unit noraise {
  if @async.is_being_cancelled() {
    @async.pause()
  }
}

///|
/// Run one ordinary application request without binding a socket. The timeout
/// covers async dispatch and producer work, even if application code cleans
/// up and returns after cancellation. The cap bounds captured response bytes;
/// a failed capture write still fails the test if the producer handles it.
/// A request body stream is opt-in via with_body_chunks. Protocol upgrades,
/// driver upload limits, and wire behavior belong in a server integration test.
pub async fn TestRequest::send(
  self : TestRequest,
  app : @web.App,
  timeout_ms~ : Int32 = 5000,
  max_response_bytes~ : Int32 = 1048576,
) -> TestResponse {
  self.send_with_dispatch(
    req => app.handle(req),
    timeout_ms~,
    max_response_bytes~,
  )
}

///|
/// Dispatch an in-process request through the supplied HostRouter, using the
/// explicitly supplied Host header. Timeout and capture limits match send.
/// This does not exercise TLS SNI, socket routing or wire behavior.
pub async fn TestRequest::send_host(
  self : TestRequest,
  router : @web.HostRouter,
  timeout_ms~ : Int32 = 5000,
  max_response_bytes~ : Int32 = 1048576,
) -> TestResponse {
  self.send_with_dispatch(
    req => router.handle(req),
    timeout_ms~,
    max_response_bytes~,
  )
}

///|
async fn TestRequest::send_with_dispatch(
  self : TestRequest,
  dispatch : async (@web.Request) -> @web.Response,
  timeout_ms~ : Int32,
  max_response_bytes~ : Int32,
) -> TestResponse {
  if timeout_ms <= 0 || max_response_bytes < 0 {
    raise TestError::InvalidLimits
  }
  @async.with_timeout(timeout_ms, async fn() {
    let inner = @http.Request::new(
      verb=self.verb,
      target=self.target,
      version=@http.Http11,
      headers=self.headers.copy(),
      body=self.body,
    )
    let request = @web.Request::new(inner, [])
    let request = match self.body_chunks {
      Some(chunks) => request.with_payload(fixture_payload(chunks))
      None => request
    }
    let res = dispatch(request)
    propagate_cancellation()
    if res.take_upgrade() is Some(_) {
      raise TestError::UnsupportedUpgrade
    }
    let inner = res.inner()
    let status = inner.status()
    let headers = inner.headers().copy()
    for cookie in res.cookies() {
      if !@http.valid_field_value(cookie) {
        raise TestError::InvalidCookie
      }
      headers.add("Set-Cookie", cookie)
    }
    let bytes = if self.verb is @http.Head || !status.allows_body() {
      b""
    } else if res.trailers() is Some(_) {
      // The in-process capture is not a wire transport with trailer support.
      raise Failure("TestKit does not capture required response trailers")
    } else if res.take_stream() is Some(produce) {
      let sink = Capture::{
        buffer: @buffer.Buffer(),
        limit: max_response_bytes,
        ended: false,
        failure: None,
      }
      produce(sink)
      propagate_cancellation()
      if sink.failure is Some(error) {
        raise error
      }
      let count = sink.buffer.length()
      if res.stream_length() is Some(declared) && declared != count.to_int64() {
        raise TestError::DeclaredLengthMismatch(declared, count)
      }
      sink.buffer.to_bytes()
    } else {
      let bytes = inner.wire_body(self.verb)
      if bytes.length() > max_response_bytes {
        raise TestError::ResponseTooLarge(max_response_bytes)
      }
      bytes
    }
    {
      status: status.code,
      headers,
      bytes,
      representation_length: res.content_length(),
    }
  })
}

///|
/// Decode a JSON response into the requested type using the same strict UTF-8
/// and JSON parsing as the untyped response accessor.
pub fn[T : @json.FromJson] TestResponse::json_as(
  self : TestResponse,
) -> T raise {
  @json.from_json(self.json())
}
