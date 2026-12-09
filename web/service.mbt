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
pub type Handler = async (Request) -> Response raise

///|
/// A service is a handler plus a stable name used for logging and debugging.
pub struct Service {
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
  { name, handler, streaming, body_limit, }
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
    err => error_response(err, self.name, req)
  }
}

///|
/// The shared error-to-response conversion for a handler failure.
fn error_response(err : Error, service : String, req : Request) -> Response {
  // A registered mapper gets first refusal; this is how a driver or a
  // middleware package puts its own error type on the HTTP status scale
  // without `web` importing it.
  match map_error(err) {
    Some(mapped) => {
      log_if_internal(mapped, service, req)
      Response::from_error(mapped)
    }
    None =>
      match err {
        HttpError::_ as e => {
          log_if_internal(e, service, req)
          Response::from_error(e)
        }
        // A body codec error reaches the boundary when a handler or
        // extractor reads a streamed payload (`Payload::read_all`). It is
        // a client error — an over-cap or malformed body — not a 500.
        @http.BodyError::TooLarge(limit~, got~) =>
          Response::from_error(HttpError::PayloadTooLarge(limit~, got~))
        @http.BodyError::BadLength(_) | @http.BodyError::BadChunkSize(_) =>
          Response::from_error(
            HttpError::BadRequest("malformed request body framing"),
          )
        @http.BodyError::ConflictingFraming(_) =>
          Response::from_error(
            HttpError::BadRequest("conflicting request body framing"),
          )
        _ => {
          let internal = HttpError::Internal(err.to_string())
          log_if_internal(internal, service, req)
          Response::from_error(internal)
        }
      }
  }
}

///|
/// Log the detail of a 500, and nothing else. A 4xx is the client's mistake and
/// is already visible in the access log; the 5xx is the one an operator has to
/// reconstruct from a log line.
fn log_if_internal(error : HttpError, service : String, req : Request) -> Unit {
  match internal_log_line(error, service, req) {
    Some(line) => eprintln(line)
    None => ()
  }
}

///|
/// The log line for a 500, or `None` for any other status.
///
/// Split out so the classification is testable: an eprintln cannot be captured
/// in-process, but which errors are logged, and what the line says, can be
/// asserted. A 4xx is the client's mistake and is already visible in the access
/// log; the 5xx is the one an operator has to reconstruct.
fn internal_log_line(
  error : HttpError,
  service : String,
  req : Request,
) -> String? {
  match error {
    HttpError::Internal(detail) =>
      Some(
        "[shanhai] 500 \{req.verb().text()} \{req.path()} service=\{service}: \{detail}",
      )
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
