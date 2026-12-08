///|
/// Absolute-form request targets (RFC 9112 §3.2.2): the target's authority is
/// authoritative, and the received `Host` field must be ignored. Dropping the
/// authority and trusting `Host` lets a proxy/forwarding layer disagree with
/// the origin about the host (host confusion, cache poisoning).

///|
fn abs_req(target : String, host : String) -> Request {
  let h = Headers::new()
  h.add("Host", host)
  Request::new(verb=Get, target~, version=Http11, headers=h, body=b"")
}

///|
test "the absolute-form authority overrides the Host field" {
  let req = abs_req("http://victim.example/secret", "attacker.example")
  assert_eq(req.path(), "/secret")
  assert_eq(req.header("host"), Some("victim.example"))
}

///|
test "an absolute-form target with only a query keeps the query" {
  let req = abs_req("http://example.com?x=1", "example.com")
  assert_eq(req.path(), "/")
  assert_eq(req.query_string(), Some("x=1"))
}

///|
test "the scheme is matched case-insensitively" {
  let req = abs_req("Http://example.com/a", "attacker.example")
  assert_eq(req.path(), "/a")
  assert_eq(req.header("host"), Some("example.com"))
}

///|
test "origin-form keeps the Host field" {
  let req = abs_req("/a", "example.com")
  assert_eq(req.path(), "/a")
  assert_eq(req.header("host"), Some("example.com"))
}
