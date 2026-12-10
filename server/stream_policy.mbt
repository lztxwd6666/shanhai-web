///|
/// Whether a streaming producer should run for this request and status.
///
/// A `HEAD` response describes the body a `GET` would return; the body itself
/// is not sent (RFC 9110 §9.3.2). A bodyless status (1xx/204/205/304) has no
/// body to send either (RFC 9110 §8.6, §15.3.5, §15.4.5). In both cases the
/// producer must not run: running it would read a file, open a socket, or
/// spend a request's worth of work on bytes that never reach the peer.
///
/// The three drivers (HTTP/1.x, HTTP/2, HTTP/3) each had their own version of
/// this rule, and only the HTTP/1.x driver got it right. One function keeps
/// them in step, and lets the rule be tested without a socket.
fn should_run_producer(verb : @http.Method, status : @http.Status) -> Bool {
  verb != @http.Method::Head && status.allows_body()
}
