///|
/// The request exposes the protocol version it arrived on. A handler that has
/// to branch on protocol (a 101 upgrade is HTTP/1.1 only) needs this, and it was
/// not exposed at all before.
async test "Request::version reports the parsed version" {
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  assert_eq(req.version(), @http.Http11)
}

///|
/// `cookie()` reads one cookie, first occurrence wins (RFC 6265 §5.4).
async test "Request::cookie reads the first occurrence" {
  let headers = @http.Headers::new()
  headers.add("Cookie", "a=1; sid=first; sid=second; b=2")
  let req = Request::new(
    @http.Request::new(verb=Get, target="/", version=Http11, headers~, body=b""),
    [],
  )
  assert_eq(req.cookie("sid"), Some("first"))
  assert_eq(req.cookie("a"), Some("1"))
  assert_eq(req.cookie("missing"), None)
}

///|
/// `with_header` rewrites one field and keeps params, extensions, and payload.
async test "Request::with_header keeps everything else" {
  let headers = @http.Headers::new()
  headers.add("Host", "old.example")
  let inner = @http.Request::new(
    verb=Get,
    target="/users/7?page=2",
    version=Http11,
    headers~,
    body=b"",
  )
  let req = Request::new(inner, [("id", "7")])
  req.extensions().set("identity", "ada")
  let updated = req.with_header("Host", "new.example")
  assert_eq(updated.header("Host"), Some("new.example"))
  // The captures, extensions, and the parsed path/query survive.
  assert_eq(updated.param("id"), Some("7"))
  assert_eq(updated.extensions().get("identity"), Some("ada"))
  assert_eq(updated.path(), "/users/7")
  assert_eq(updated.query_string(), Some("page=2"))
  // The original request is untouched.
  assert_eq(req.header("Host"), Some("old.example"))
}

///|
/// The peer address comes from the transport, through the extensions. It did
/// not exist at all, so a rate limiter, an audit log, or a per-IP policy had no
/// way to see the client.
async test "Request::peer_addr reads what the driver stored" {
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  // Nothing stored yet: a transport that cannot report an address.
  assert_eq(req.peer_addr(), None)
  req.extensions().set(PEER_ADDR_KEY, "203.0.113.7:54321")
  assert_eq(req.peer_addr(), Some("203.0.113.7:54321"))
}
