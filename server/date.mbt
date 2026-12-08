///|
/// Whether a response status should carry a `Date` header.
///
/// RFC 9110 §6.6.1: a server with a reliable clock MUST send `Date` on every
/// response other than 1xx; a 1xx or 5xx MAY include it. Interim 1xx responses
/// are written outside the normal head path, so this simply gates on ">= 200".
pub fn status_takes_date(code : Int32) -> Bool {
  code >= 200
}

///|
/// The current time as an IMF-fixdate `Date` header value.
///
/// Wall-clock is correct here: `Date` is civil time, not elapsed time.
pub fn current_date_value() -> String {
  @http.format_http_date(@util.now_millis() / 1000L)
}
