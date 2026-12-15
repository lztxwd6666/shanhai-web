///|
/// The shape every handler has.
///
/// MoonBit has no impls for function types and no associated types, so the
/// framework cannot dispatch an arity-generic `Handler<Args>` the way actix
/// does. Instead one shape is used everywhere — `async (Request) -> Response` —
/// and extraction happens through explicit accessors (`req.json()`, `req.query()`)
/// or through typed wrappers that call those accessors.
///
/// The `raise` is part of the contract: a handler may raise, and
/// `Service::call_or_error` is where that becomes a response. Dropping it from
/// this line is a silent regression — every handler still compiles, because
/// MoonBit infers the effect, so the only symptom is that the type stops
/// describing what the docs promise. `web/handler_contract_test.mbt` pins it.
pub type Handler = async (Request) -> Response

///|
/// A service is a handler plus a stable name used for logging and debugging.
pub struct Service {
  priv matched_route_pattern : String?
  name : String
  handler : Handler
  /// Whether this route reads its body incrementally.
  ///
  /// A route that uploads or proxies declares it at registration; the driver
  /// hands the connection's payload instead of buffering the body. It is a
  /// route property, not a client-controlled header: a client cannot ask the
  /// server to stream.
  streaming : Bool
  /// The buffered body cap for this route, in bytes. `None` uses the server
  /// default.
  body_limit : Int64?
}

///|
pub fn Service::new(
  name : String,
  handler : Handler,
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> Service {
  { name, handler, streaming, body_limit, matched_route_pattern: None, }
}

///|
/// The buffered body cap this service declares, if any.
pub fn Service::body_limit(self : Service) -> Int64? {
  self.body_limit
}

///|
/// Whether the service reads its body incrementally.
pub fn Service::is_streaming(self : Service) -> Bool {
  self.streaming
}

///|
/// Call the handler.
pub async fn Service::call(self : Service, req : Request) -> Response {
  (self.handler)(req)
}

///|
pub fn Service::name(self : Service) -> String {
  self.name
}

///|
/// The request-extension key where web records the log-only detail of a 5xx.
///
/// The detail never reaches the client: it lives in the request extensions,
/// which only in-process middleware can read. `@shanhai/middleware`'s logger
/// is the reader that turns it into a log line.
pub const ERROR_DETAIL_KEY : String = "error-detail"

///|
/// Convert a raised error into a response. This is the single place handler
/// errors become responses; middleware and the server both use it.
///
/// A 500 drops its detail from the wire (that is correct — a stack message or a
/// connection string must not reach a client), but the detail is logged here so
/// the operator can find out what happened. Without this the framework was
/// silent on the one path that matters most: the `HttpError::Internal` doc
/// comment promised "details are logged, never sent" while nothing logged.
pub async fn Service::call_or_error(self : Service, req : Request) -> Response {
  self.call(req) catch {
    err => {
      let mapped = match map_error(err) {
        Some(mapped) => mapped
        None =>
          match err {
            HttpError::_ as e => e
            // A body codec error reaches the boundary when a handler or
            // extractor reads a streamed payload (`Payload::read_all`). It is
            // a client error — an over-cap or malformed body — not a 500.
            @http.BodyError::TooLarge(limit~, got~) =>
              HttpError::PayloadTooLarge(limit~, got~)
            @http.BodyError::BadLength(_) | @http.BodyError::BadChunkSize(_) =>
              HttpError::BadRequest("malformed request body framing")
            @http.BodyError::ConflictingFraming(_) =>
              HttpError::BadRequest("conflicting request body framing")
            _ => HttpError::Internal(err.to_string())
          }
      }
      // The log-only detail of a server-side failure. It is recorded before
      // the response is built and never becomes part of it: `Internal` drops
      // its detail on the way to the wire, and the extension bag is invisible
      // to the client. The logger middleware reads it back for 5xx.
      match log_detail(mapped) {
        Some(detail) => req.extensions().set(ERROR_DETAIL_KEY, detail)
        None => ()
      }
      Response::from_error(mapped)
    }
  }
}

///|
/// The detail of an error worth logging, or `None` when there is none.
///
/// Only a server-side failure has one: a 4xx is the client's mistake and its
/// message is already the response body, so there is nothing extra to say.
/// A `Status` of 5xx or more does have a detail, and the message it carries
/// is the response body by contract, so the log repeats it rather than
/// revealing something new.
fn log_detail(error : HttpError) -> String? {
  match error {
    HttpError::Internal(detail) => Some(detail)
    HttpError::Status(code~, message~) =>
      if code >= 500 {
        Some(message)
      } else {
        None
      }
    _ => None
  }
}

///|
async test "service maps error" {
  let svc = Service::new("boom", _req => raise HttpError::Forbidden("nope"))
  let h = @http.Headers::new()
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 403)
}
