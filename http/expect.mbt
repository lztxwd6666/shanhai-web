///|
/// The `Expect` request header (RFC 9110 §10.1.1).
///
/// Only `100-continue` is defined. A client that sends it waits for the server's
/// interim response before sending the body, so a server that ignores the header
/// and reads anyway deadlocks the exchange.
#derive(Eq, Debug)
pub(all) enum Expect {
  /// No `Expect` header, or `100-continue` with a body already permitted.
  None
  /// `Expect: 100-continue`.
  Continue
  /// An expectation this server does not implement; answer `417`.
  Unsupported(String)
}

///|
/// Read the expectation from a request head.
pub fn expect_of(headers : Headers) -> Expect {
  match headers.get("expect") {
    None => Expect::None
    Some(v) =>
      if ascii_eq_ignore_case(v.trim(), "100-continue") {
        Expect::Continue
      } else {
        Expect::Unsupported(v.trim().to_owned())
      }
  }
}

///|
/// The interim response to write before reading the body.
pub fn continue_response() -> Bytes {
  @utf8.encode("HTTP/1.1 100 Continue\r\n\r\n")
}

///|
test "expect parsing" {
  let h = Headers::new()
  assert_eq(expect_of(h), Expect::None)
  h.add("Expect", "100-continue")
  assert_eq(expect_of(h), Expect::Continue)
  h.set("Expect", "100-CONTINUE")
  assert_eq(expect_of(h), Expect::Continue)
  h.set("Expect", "teapot")
  assert_eq(expect_of(h), Expect::Unsupported("teapot"))
}

///|
test "continue response is the canonical interim" {
  assert_eq(
    @utf8.decode_lossy(continue_response()),
    "HTTP/1.1 100 Continue\r\n\r\n",
  )
}
