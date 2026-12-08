///|
/// An HTTP cookie (RFC 6265 and the `SameSite` attribute of RFC 6265bis).
///
/// Two directions, one type: a client sends `Cookie: a=1; b=2`, a server answers
/// with one `Set-Cookie` per cookie plus attributes. Parsing and formatting live
/// together because a bug in either corrupts the session layer.
#derive(Eq, Debug)
pub(all) struct Cookie {
  name : String
  value : String
  /// `Path` attribute.
  path : String?
  /// `Domain` attribute.
  domain : String?
  /// `Expires`, kept as the raw HTTP-date text: formatting needs the clock, and
  /// the caller owns that.
  expires : String?
  /// `Max-Age` in seconds.
  max_age : Int64?
  secure : Bool
  http_only : Bool
  /// `Lax`, `Strict`, or `None`.
  same_site : String?
}

///|
/// Errors from parsing a cookie header.
#derive(Debug, Eq)
pub(all) suberror CookieError {
  /// No `=` between a name and a value.
  Malformed(String)
  /// A name or value contained bytes that are not allowed.
  Invalid(String)
}

///|
/// Cookie names and values are tokens: no control characters, no whitespace,
/// and no separators that would break the header grammar.
fn valid_cookie_octet(c : Char) -> Bool {
  match c {
    ' ' | '"' | ',' | ';' | '\\' => false
    '\u{0}'..<='\u{1f}' | '\u{7f}' => false
    _ => true
  }
}

///|
/// Whether a cookie name is syntactically usable.
pub fn valid_cookie_name(name : StringView) -> Bool {
  if name.length() == 0 {
    return false
  }
  for c in name {
    guard valid_cookie_octet(c) else { return false }
    guard c != '=' else { return false }
  }
  true
}

///|
/// Parse the value of a `Cookie` header into name/value pairs.
///
/// Errors are per-cookie: a malformed pair is skipped rather than failing the
/// whole header, because browsers send multiple cookies and one bad one should
/// not break a session lookup. Use `parse_strict` when a malformed header is a
/// client error.
pub fn parse_request(header : StringView) -> Array[(String, String)] {
  let out = []
  for part in header.split(";") {
    let text = part.trim()
    if text.length() == 0 {
      continue
    }
    match text.find("=") {
      None => ()
      Some(eq) => {
        let name = text[:eq].trim()
        let value = text[eq + 1:].trim()
        if valid_cookie_name(name) {
          out.push((name.to_owned(), value.to_owned()))
        }
      }
    }
  }
  out
}

///|
/// Parse the value of a `Cookie` header, failing on the first malformed pair.
pub fn parse_request_strict(
  header : StringView,
) -> Array[(String, String)] raise CookieError {
  let out = []
  for part in header.split(";") {
    let text = part.trim()
    if text.length() == 0 {
      continue
    }
    let eq = match text.find("=") {
      None => raise CookieError::Malformed(header.to_owned())
      Some(i) => i
    }
    let name = text[:eq].trim()
    let value = text[eq + 1:].trim()
    guard valid_cookie_name(name) else {
      raise CookieError::Invalid(name.to_owned())
    }
    out.push((name.to_owned(), value.to_owned()))
  }
  out
}

///|
/// Parse one `Set-Cookie` value into a `Cookie`.
///
/// Attribute names are case-insensitive; unknown attributes are ignored, which
/// is what RFC 6265 §5.2 prescribes.
pub fn parse_set_cookie(value : StringView) -> Cookie raise CookieError {
  let parts = value.split(";").collect()
  guard parts.length() > 0 else {
    raise CookieError::Malformed(value.to_owned())
  }
  let first = parts[0]
  let eq = match first.find("=") {
    None => raise CookieError::Malformed(value.to_owned())
    Some(i) => i
  }
  let name = first[:eq].trim()
  let raw_value = first[eq + 1:].trim()
  guard valid_cookie_name(name) else {
    raise CookieError::Invalid(name.to_owned())
  }
  guard valid_cookie_value(raw_value) else {
    raise CookieError::Invalid(raw_value.to_owned())
  }
  let mut cookie : Cookie = {
    name: name.to_owned(),
    value: raw_value.to_owned(),
    path: None,
    domain: None,
    expires: None,
    max_age: None,
    secure: false,
    http_only: false,
    same_site: None,
  }
  for i in 1..<parts.length() {
    let attr = parts[i].trim()
    if attr.length() == 0 {
      continue
    }
    let (key, val) = match attr.find("=") {
      Some(j) => (attr[:j].trim(), attr[j + 1:].trim())
      None => (attr, "")
    }
    if ascii_eq_ignore_case(key, "path") {
      cookie = { ..cookie, path: Some(val.to_owned()), }
    } else if ascii_eq_ignore_case(key, "domain") {
      cookie = { ..cookie, domain: Some(val.to_owned()), }
    } else if ascii_eq_ignore_case(key, "expires") {
      cookie = { ..cookie, expires: Some(val.to_owned()), }
    } else if ascii_eq_ignore_case(key, "max-age") {
      cookie = { ..cookie, max_age: parse_int64(val), }
    } else if ascii_eq_ignore_case(key, "secure") {
      cookie = { ..cookie, secure: true, }
    } else if ascii_eq_ignore_case(key, "httponly") {
      cookie = { ..cookie, http_only: true, }
    } else if ascii_eq_ignore_case(key, "samesite") {
      cookie = { ..cookie, same_site: Some(canonical_same_site(val)), }
    }
  }
  cookie
}

///|
/// Whether a cookie value uses only the characters RFC 6265 permits.
pub fn valid_cookie_value(value : StringView) -> Bool {
  for c in value {
    guard valid_cookie_octet(c) else { return false }
  }
  true
}

///|
/// Normalize `SameSite` to `Lax` / `Strict` / `None`; anything else is dropped.
fn canonical_same_site(value : StringView) -> String {
  if ascii_eq_ignore_case(value, "strict") {
    "Strict"
  } else if ascii_eq_ignore_case(value, "none") {
    "None"
  } else {
    "Lax"
  }
}

///|
fn parse_int64(text : StringView) -> Int64? {
  let t = text.trim()
  if t.length() == 0 {
    return None
  }
  Some(@string.parse_int64(t)) catch {
    _ => None
  }
}

///|
/// Serialize a cookie as a `Set-Cookie` value.
///
/// Attributes are emitted in the order RFC 6265 §4.1 examples use; `Path=/` is
/// the default when none is given because a cookie without a path is scoped to
/// the request's directory, which surprises everyone.
pub fn Cookie::to_set_cookie(self : Cookie) -> String {
  let out = @buffer.Buffer()
  out.write_string_utf8(self.name)
  out.write_byte(b'=')
  out.write_string_utf8(self.value)
  out.write_string_utf8("; Path=")
  match self.path {
    Some(p) => out.write_string_utf8(p)
    None => out.write_string_utf8("/")
  }
  match self.domain {
    Some(d) => {
      out.write_string_utf8("; Domain=")
      out.write_string_utf8(d)
    }
    None => ()
  }
  match self.expires {
    Some(e) => {
      out.write_string_utf8("; Expires=")
      out.write_string_utf8(e)
    }
    None => ()
  }
  match self.max_age {
    Some(n) => {
      out.write_string_utf8("; Max-Age=")
      out.write_string_utf8(n.to_string())
    }
    None => ()
  }
  if self.secure {
    out.write_string_utf8("; Secure")
  }
  if self.http_only {
    out.write_string_utf8("; HttpOnly")
  }
  match self.same_site {
    Some(s) => {
      out.write_string_utf8("; SameSite=")
      out.write_string_utf8(s)
      // RFC 6265bis: a browser rejects `SameSite=None` without `Secure`, so a
      // cookie emitted that way is silently dropped and the session breaks.
      // Emit `Secure` whenever `None` is requested, even if the config forgot.
      if s == "None" && !self.secure {
        out.write_string_utf8("; Secure")
      }
    }
    None => ()
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
test "parse a request cookie header" {
  let pairs = parse_request("a=1; b=two; broken; =x; c=3")
  assert_eq(pairs, [("a", "1"), ("b", "two"), ("c", "3")])
}

///|
test "parse request strict rejects malformed" {
  let r = try {
    ignore(parse_request_strict("a=1; broken"))
    false
  } catch {
    CookieError::Malformed(_) => true
    _ => fail("wrong error")
  }
  assert_true(r)
}

///|
test "parse set-cookie with attributes" {
  let c = parse_set_cookie(
    "sid=abc123; Path=/app; Domain=example.com; Max-Age=3600; Secure; HttpOnly; SameSite=Strict",
  ) catch {
    _ => fail("parse failed")
  }
  assert_eq(c.name, "sid")
  assert_eq(c.value, "abc123")
  assert_eq(c.path, Some("/app"))
  assert_eq(c.domain, Some("example.com"))
  assert_eq(c.max_age, Some(3600L))
  assert_true(c.secure)
  assert_true(c.http_only)
  assert_eq(c.same_site, Some("Strict"))
}

///|
test "set-cookie round trip" {
  let original = Cookie::{
    name: "sid",
    value: "v1",
    path: Some("/"),
    domain: None,
    expires: Some("Wed, 21 Oct 2015 07:28:00 GMT"),
    max_age: Some(120L),
    secure: true,
    http_only: true,
    same_site: Some("Lax"),
  }
  let text = original.to_set_cookie()
  let parsed = parse_set_cookie(text) catch { _ => fail("reparse failed") }
  assert_eq(parsed, original)
}

///|
test "a cookie without a path gets /" {
  let c = Cookie::{
    name: "a",
    value: "b",
    path: None,
    domain: None,
    expires: None,
    max_age: None,
    secure: false,
    http_only: false,
    same_site: None,
  }
  assert_eq(c.to_set_cookie(), "a=b; Path=/")
}

///|
test "invalid cookie names are rejected" {
  assert_false(valid_cookie_name(""))
  assert_false(valid_cookie_name("a b"))
  assert_false(valid_cookie_name("a;b"))
  assert_true(valid_cookie_name("__Host-sid"))
}
