///|
/// Host identity: the reduction every subsystem has to agree on.

///|
test "normalize_host folds ASCII case and strips the port" {
  assert_eq(normalize_host("Example.COM:8443"), Some("example.com"))
  assert_eq(normalize_host("example.com"), Some("example.com"))
  assert_eq(normalize_host("EXAMPLE.COM"), Some("example.com"))
  assert_eq(normalize_host("example.com:8443"), Some("example.com"))
}

///|
test "strips one trailing dot" {
  assert_eq(normalize_host("example.com."), Some("example.com"))
  assert_eq(normalize_host("Example.COM."), Some("example.com"))
  // A second dot is a malformed name, not a name with a root label.
  assert_eq(normalize_host("example.com.."), None)
  assert_eq(normalize_host("."), None)
}

///|
test "keeps a bracketed IPv6 literal" {
  assert_eq(normalize_host("[::1]:8443"), Some("[::1]"))
  assert_eq(normalize_host("[::1]"), Some("[::1]"))
  assert_eq(normalize_host("[0:0:0:0:0:0:0:1]"), Some("[0:0:0:0:0:0:0:1]"))
  // The hex letters fold, the colons do not.
  assert_eq(normalize_host("[2001:DB8::1]"), Some("[2001:db8::1]"))
  // Two spellings of one address stay two identities.
  assert_true(normalize_host("[::1]") != normalize_host("[0:0:0:0:0:0:0:1]"))
}

///|
test "rejects userinfo, spaces, and non-numeric ports" {
  assert_eq(normalize_host("user@example.com"), None)
  assert_eq(normalize_host("user:secret@example.com"), None)
  assert_eq(normalize_host("exa mple.com"), None)
  assert_eq(normalize_host("example.com\t"), None)
  assert_eq(normalize_host("example.com:80x"), None)
  assert_eq(normalize_host("example.com:"), None)
  assert_eq(normalize_host("example.com:8443:80"), None)
  assert_eq(normalize_host(""), None)
  assert_eq(normalize_host("example.com/path"), None)
}

///|
test "rejects a malformed IPv6 literal" {
  assert_eq(normalize_host("[::1"), None)
  assert_eq(normalize_host("[]"), None)
  assert_eq(normalize_host("[]:8443"), None)
  assert_eq(normalize_host("[not-an-ip]"), None)
  assert_eq(normalize_host("[::1]x"), None)
  assert_eq(normalize_host("[::1]:"), None)
}

///|
test "host cache does not follow post-construction header mutation" {
  let h = Headers::new()
  h.add("Host", "first.example")
  let req = Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  h.set("Host", "other.example")
  assert_eq(req.header("host"), Some("other.example"))
  assert_eq(req.host(), Some("first.example"))
}

///|
test "a request without a Host names no host" {
  let req = Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=Headers::new(),
    body=b"",
  )
  assert_eq(req.host(), None)
}

///|
test "the host cache normalizes the header it was built from" {
  let h = Headers::new()
  h.add("Host", "Example.COM:8443")
  let req = Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  assert_eq(req.host(), Some("example.com"))
}
