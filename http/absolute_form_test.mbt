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

///|
test "an absolute-form authority with userinfo names the target host" {
  let req = abs_req(
    "http://user:secret@victim.example:8080/x", "attacker.example",
  )
  assert_eq(req.path(), "/x")
  // The userinfo is not the host, and the secret must not travel further.
  assert_eq(req.header("host"), Some("victim.example:8080"))
  assert_eq(req.host(), Some("victim.example"))
}

///|
test "an absolute-form authority of only a userinfo keeps the Host field" {
  let req = abs_req("http://user@example.com/x", "attacker.example")
  assert_eq(req.header("host"), Some("example.com"))
  assert_eq(req.host(), Some("example.com"))
}

///|
test "an absolute-form authority that names no host keeps the Host field" {
  let req = abs_req("http://user@/x", "attacker.example")
  assert_eq(req.header("host"), Some("attacker.example"))
}

///|
/// RFC 3986 §3.4: both slash and question mark are legal query data.
/// When the URI has no path, the query must not become the path.
test "an absolute-form query with a slash keeps its authority and path" {
  let req = abs_req("https://[::1]:8443?next=/notes?sort=asc", "[::1]:8443")
  assert_eq(req.path(), "/")
  assert_eq(req.query_string(), Some("next=/notes?sort=asc"))
  assert_eq(req.header("host"), Some("[::1]:8443"))
  assert_eq(
    split_target("http://example.org/notes?next=https://example.org/archive"),
    ("/notes", Some("next=https://example.org/archive")),
  )
}
