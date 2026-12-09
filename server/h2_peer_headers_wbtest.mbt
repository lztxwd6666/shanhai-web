///|
/// A crafted HTTP/2 header block must not kill the process.
///
/// `Headers::add` aborts on a field that cannot go on the wire — correct for a
/// handler, fatal for peer input. The HPACK reader rejects an uppercase name
/// and a connection-specific field, but not a name that is simply not a token.
/// Before this, a HEADERS frame carrying `x bad: 1` reached `add` and the
/// abort killed the whole server, not just that request.
test "an invalid peer header field is dropped, not aborted" {
  let req : @http2.StreamRequest = {
    stream_id: 1,
    verb: "GET",
    target: "/",
    scheme: "https",
    authority: None,
    headers: [{ name: "x bad", value: "1", }, { name: "x-ok", value: "2", }],
    has_body: false,
  }
  // The call must return; an abort would terminate the test process.
  let headers = request_headers(req)
  assert_eq(headers.get("x-ok"), Some("2"))
  assert_eq(headers.get("x bad"), None)
}

///|
/// A control byte in `:authority` is peer input too: it becomes Host, and an
/// invalid value must be dropped rather than abort.
test "an invalid authority is dropped, not aborted" {
  let req : @http2.StreamRequest = {
    stream_id: 1,
    verb: "GET",
    target: "/",
    scheme: "https",
    authority: Some("a\u{01}b"),
    headers: [],
    has_body: false,
  }
  let headers = request_headers(req)
  assert_eq(headers.get("Host"), None)
}
