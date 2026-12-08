///|
/// An HTTP status code with its reason phrase.
///
/// Shanhai stores the reason phrase beside the code because applications may
/// override it and because a wire-exact serializer needs it.
pub struct Status {
  code : Int32
  reason : String
}

///|
pub fn Status::new(code : Int32, reason : String) -> Status {
  { code, reason, }
}

///|
/// The canonical reason phrase for a status code, or the empty string.
pub fn reason_of(code : Int32) -> String {
  match code {
    100 => "Continue"
    101 => "Switching Protocols"
    102 => "Processing"
    103 => "Early Hints"
    200 => "OK"
    201 => "Created"
    202 => "Accepted"
    203 => "Non-Authoritative Information"
    204 => "No Content"
    205 => "Reset Content"
    206 => "Partial Content"
    207 => "Multi-Status"
    208 => "Already Reported"
    226 => "IM Used"
    300 => "Multiple Choices"
    301 => "Moved Permanently"
    302 => "Found"
    303 => "See Other"
    304 => "Not Modified"
    305 => "Use Proxy"
    307 => "Temporary Redirect"
    308 => "Permanent Redirect"
    400 => "Bad Request"
    401 => "Unauthorized"
    402 => "Payment Required"
    403 => "Forbidden"
    404 => "Not Found"
    405 => "Method Not Allowed"
    406 => "Not Acceptable"
    407 => "Proxy Authentication Required"
    408 => "Request Timeout"
    409 => "Conflict"
    410 => "Gone"
    411 => "Length Required"
    412 => "Precondition Failed"
    413 => "Content Too Large"
    414 => "URI Too Long"
    415 => "Unsupported Media Type"
    416 => "Range Not Satisfiable"
    417 => "Expectation Failed"
    418 => "I'm a teapot"
    421 => "Misdirected Request"
    422 => "Unprocessable Content"
    423 => "Locked"
    424 => "Failed Dependency"
    425 => "Too Early"
    426 => "Upgrade Required"
    428 => "Precondition Required"
    429 => "Too Many Requests"
    431 => "Request Header Fields Too Large"
    451 => "Unavailable For Legal Reasons"
    500 => "Internal Server Error"
    501 => "Not Implemented"
    502 => "Bad Gateway"
    503 => "Service Unavailable"
    504 => "Gateway Timeout"
    505 => "HTTP Version Not Supported"
    506 => "Variant Also Negotiates"
    507 => "Insufficient Storage"
    508 => "Loop Detected"
    510 => "Not Extended"
    511 => "Network Authentication Required"
    _ => ""
  }
}

///|
/// Build a status from a bare code, using the canonical reason when one exists.
pub fn Status::of(code : Int32) -> Status {
  { code, reason: reason_of(code), }
}

///|
pub fn Status::is_success(self : Status) -> Bool {
  self.code >= 200 && self.code < 300
}

///|
pub fn Status::is_redirect(self : Status) -> Bool {
  self.code >= 300 && self.code < 400
}

///|
pub fn Status::is_client_error(self : Status) -> Bool {
  self.code >= 400 && self.code < 500
}

///|
pub fn Status::is_server_error(self : Status) -> Bool {
  self.code >= 500 && self.code < 600
}

///|
/// Whether a response with this status may carry a body at all.
/// `Head` requests and 1xx/204/304 responses are bodyless regardless.
pub fn Status::allows_body(self : Status) -> Bool {
  match self.code {
    // RFC 9110 §15.3.6: 205 must not generate content; §15.3.5 and §15.4.5
    // make 204 and 304 bodyless, and 1xx carries no content either.
    100..<200 | 204 | 205 | 304 => false
    _ => true
  }
}

///|
test "reason phrases" {
  assert_eq(Status::of(404).reason, "Not Found")
  assert_eq(Status::of(299).reason, "")
  assert_eq(Status::of(503).reason, "Service Unavailable")
}

///|
test "status classes" {
  assert_true(Status::of(200).is_success())
  assert_true(Status::of(301).is_redirect())
  assert_true(Status::of(404).is_client_error())
  assert_true(Status::of(500).is_server_error())
  assert_false(Status::of(200).is_client_error())
}

///|
test "bodyless statuses" {
  assert_false(Status::of(204).allows_body())
  assert_false(Status::of(304).allows_body())
  assert_true(Status::of(200).allows_body())
}
