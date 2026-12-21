///|
/// The classification of a completed request/response observed by the server.
#derive(Eq, Debug)
pub(all) enum RequestOutcomeKind {
  /// The request reached application dispatch (including 404/405/OPTIONS and
  /// ordinary error responses built by the framework).
  Completed
  /// Malformed request line, head, framing, or body framing (400).
  ParseError
  /// The head deadline expired (408).
  HeadTimeout
  /// The body deadline expired (408).
  BodyTimeout
  /// A request body exceeded its declared or default cap (413).
  BodyTooLarge
  /// The request head exceeded header limits (431).
  HeaderTooLarge
  /// An unsupported `Expect` value was rejected (417).
  ExpectationFailed
}

///|
/// The stable snake_case label for metrics and logs.
pub fn RequestOutcomeKind::label(self : RequestOutcomeKind) -> String {
  match self {
    Completed => "completed"
    ParseError => "parse_error"
    HeadTimeout => "head_timeout"
    BodyTimeout => "body_timeout"
    BodyTooLarge => "body_too_large"
    HeaderTooLarge => "header_too_large"
    ExpectationFailed => "expectation_failed"
  }
}

///|
/// One completed request/response, delivered to `server.Config::request_observer`.
///
/// `verb` and `path` are bounded safe parsed values (empty when the head
/// could not be parsed). `route_pattern` is the matched registered pattern when
/// dispatch resolved one. `peer` is the transport peer address when available.
/// No body or header text is included.
#derive(Eq, Debug)
pub(all) struct RequestOutcome {
  verb : String
  path : String
  status : Int32
  duration_ms : Int64
  outcome : RequestOutcomeKind
  route_pattern : String?
  peer : String?
}

///|
/// A synchronous request-outcome observer callback. Raising is contained by
/// the server; the response is never disturbed by an observer failure.
pub type RequestObserver = (RequestOutcome) -> Unit raise
