///|
/// Cookie attribute rules that browsers enforce (RFC 6265bis).

///|
test "SameSite=None always carries Secure" {
  // A browser drops `SameSite=None` without `Secure`, so emitting one would
  // silently break the session. The serializer must add Secure.
  let c = Cookie::{
    name: "sid",
    value: "v",
    path: Some("/"),
    domain: None,
    expires: None,
    max_age: None,
    secure: false,
    http_only: false,
    same_site: Some("None"),
  }
  let text = c.to_set_cookie()
  assert_true(text.contains("SameSite=None"), msg=text)
  assert_true(text.contains("Secure"), msg=text)
}

///|
test "SameSite=Lax does not force Secure" {
  let c = Cookie::{
    name: "sid",
    value: "v",
    path: Some("/"),
    domain: None,
    expires: None,
    max_age: None,
    secure: false,
    http_only: false,
    same_site: Some("Lax"),
  }
  let text = c.to_set_cookie()
  assert_false(text.contains("Secure"), msg=text)
}

///|
test "an unquoted comma in a cookie value is rejected" {
  // RFC 6265bis cookie-octet excludes `,`; a value with one corrupts the
  // Set-Cookie grammar.
  assert_false(valid_cookie_value("a,b"))
}
