///|
/// EOF is an I/O condition, not a parse verdict.
///
/// `http.ParseError::UnexpectedEof` exists for a peer that ended the stream
/// before a head was complete. The HTTP/1.x driver must treat that as a closed
/// connection (nothing to answer), while a genuinely malformed message still
/// gets a 400. Before the split, EOF was reported as `Malformed("unexpected
/// EOF in request head")`, so every half-arrived request wrote a 400 into a
/// socket the peer had already closed — noisy and, on a TLS transport, two
/// chances to turn a clean shutdown into an error.

///|
/// A partially received head followed by EOF: no bytes are written back.
async test "EOF in a partial head closes without a 400" {
  let app = @web.App::new()
  let app = app.get("/", _ => @web.Response::text("hi")) catch {
    _ => fail("route")
  }
  // A request line and one field, no terminating blank line.
  let (output, closed) = drive(app, b"GET / HTTP/1.1\r\nHost: a\r\n")
  assert_true(closed)
  assert_eq(output.length(), 0, msg=@utf8.decode_lossy(output))
}

///|
/// A malformed request line (not a truncation) still answers 400.
async test "a malformed head still answers 400" {
  let app = @web.App::new()
  let (output, _) = drive(app, b"NOT A REQUEST\r\n\r\n")
  assert_true(
    @utf8.decode_lossy(output).has_prefix("HTTP/1.1 400"),
    msg=@utf8.decode_lossy(output),
  )
}

///|
/// The EOF error is distinct from Malformed at the parser boundary, so a
/// caller can tell "read more" from "this cannot be a message".
test "UnexpectedEof is its own variant" {
  let eof : @http.ParseError = @http.ParseError::UnexpectedEof
  let malformed : @http.ParseError = @http.ParseError::Malformed("bad")
  assert_true(eof != malformed)
}
