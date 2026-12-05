///|
/// The framework's error type. A handler may `raise` any of these; the
/// framework converts it to a response with `to_response`.
#derive(Debug, Eq)
pub(all) suberror HttpError {
  /// An explicit status with a message body.
  Status(code~ : Int32, message~ : String)
  /// The route exists but the request was malformed (bad JSON, missing param).
  BadRequest(String)
  /// Authentication is required.
  Unauthorized(String)
  /// The caller is authenticated but not permitted.
  Forbidden(String)
  /// The resource does not exist.
  NotFound(String)
  /// The method is known but not allowed on this resource.
  MethodNotAllowed(String)
  /// The request body exceeds the configured cap.
  PayloadTooLarge(limit~ : Int64, got~ : Int64)
  /// The server failed; details are logged, never sent.
  Internal(String)
}

///|
/// Convert an error into the status and safe message a client may see.
///
/// Internal errors deliberately drop their detail: the string is for the log,
/// not the wire.
pub fn to_response(error : HttpError) -> (Int32, String) {
  match error {
    Status(code~, message~) => (code, message)
    BadRequest(msg) => (400, msg)
    Unauthorized(msg) => (401, msg)
    Forbidden(msg) => (403, msg)
    NotFound(msg) => (404, msg)
    MethodNotAllowed(msg) => (405, msg)
    PayloadTooLarge(limit~, got~) =>
      (413, "request body too large (limit \{limit}, got \{got})")
    Internal(_) => (500, "internal server error")
  }
}

///|
/// Map any error that reaches the framework boundary onto an `HttpError`.
///
/// The framework does not import `db` or `middleware` (that would invert the
/// layer graph), so a package that can raise its own error type registers a
/// mapping once at startup. Until then, an unmapped error is a 500 with its
/// detail dropped.
let error_mappers : Array[(Error) -> HttpError?] = []

///|
/// Register a mapper used when a handler raises an error the framework does not
/// know. Call this once, at startup, before serving.
pub fn register_error_mapper(f : (Error) -> HttpError?) -> Unit {
  error_mappers.push(f)
}

///|
/// Translate an arbitrary error into an `HttpError`, or `None` if no mapper
/// claims it.
pub fn map_error(err : Error) -> HttpError? {
  for f in error_mappers {
    if f(err) is Some(mapped) {
      return Some(mapped)
    }
  }
  None
}

///|
test "error mapping" {
  assert_eq(to_response(NotFound("no such user")), (404, "no such user"))
  assert_eq(
    to_response(PayloadTooLarge(limit=10L, got=20L)),
    (413, "request body too large (limit 10, got 20)"),
  )
  assert_eq(
    to_response(Internal("db password leaked in stack")),
    (500, "internal server error"),
  )
}
