///|
/// The extension key a handler reads the session payload from.
///
/// A constant, not a literal: `session` and `session_store` are interchangeable
/// backends for the same contract, so a rename must not let them disagree.
pub const SESSION_KEY : String = "session"

///|
/// The extension key a handler writes a new session payload to.
pub const SESSION_NEW_KEY : String = "session-new"

///|
/// Session cookie configuration.
pub struct SessionConfig {
  /// Cookie name.
  name : String
  /// Secret used for HMAC signing. Must be at least 16 bytes in production.
  secret : Bytes
  /// `Secure` attribute (TLS-only cookies).
  secure : Bool
  /// `HttpOnly` attribute.
  http_only : Bool
  /// `SameSite` attribute: "Lax", "Strict", or "None".
  same_site : String
  /// Lifetime in seconds; 0 means a session cookie (browser-lifetime).
  max_age : Int32
}

///|
pub fn SessionConfig::new(
  name~ : String = "shanhai.sid",
  secret~ : Bytes,
) -> SessionConfig {
  { name, secret, secure: true, http_only: true, same_site: "Lax", max_age: 0, }
}

///|
/// Serialize a session value as `name=payload.signature`.
///
/// The payload is the raw value; the signature is HMAC-SHA1 over the payload,
/// rendered as hex. This is a *signed*, not encrypted, cookie: the payload is
/// visible to the client, so the value must not contain secrets.
pub fn sign_cookie(config : SessionConfig, value : BytesView) -> String {
  let mac = @util.hmac_sha1(config.secret, value)
  let encoded = @percent.encode_bytes(value)
  encoded + "." + @util.hex(mac)
}

///|
/// Verify and extract a signed cookie value.
///
/// The signature is hex, which never contains a `.`, so the separator is the
/// **last** dot. Splitting on the first dot would break any payload whose
/// percent-encoded form still contains a dot (`.` is unreserved, so it is not
/// escaped) — e.g. a JSON body or an email — making those sessions silently
/// unverifiable.
pub fn verify_cookie(config : SessionConfig, raw : StringView) -> Bytes? {
  let dot = match raw.rev_find(".") {
    Some(i) => i
    None => return None
  }
  let payload_text = raw[:dot]
  let sig_text = raw[dot + 1:]
  let payload = @percent.decode_to_bytes(payload_text) catch {
    _ => return None
  }
  let expected = @util.hmac_sha1(config.secret, payload)
  let expected_hex = @util.hex(expected)
  if expected_hex.length() != sig_text.length() {
    return None
  }
  // Compare hex text in constant time.
  let given = @utf8.encode(sig_text)
  let expected_bytes = @utf8.encode(expected_hex)
  if @util.constant_time_eq(given, expected_bytes) {
    Some(payload)
  } else {
    None
  }
}

///|
/// Build the session middleware.
///
/// Reads the signed cookie into `extensions["session"]` and re-issues the
/// cookie on the way out only when the handler set `extensions["session-new"]`.
pub fn session(config~ : SessionConfig) -> @web.Layer {
  @web.Layer::new("session", (req, next) => {
    match cookie_value(req.header("cookie").unwrap_or(""), config.name) {
      Some(raw) =>
        match verify_cookie(config, raw) {
          Some(value) =>
            req.extensions().set(SESSION_KEY, @utf8.decode_lossy(value))
          None => ()
        }
      None => ()
    }
    let response = next.call_or_error(req)
    match req.extensions().get(SESSION_NEW_KEY) {
      Some(value) => {
        let cookie = sign_cookie(config, @utf8.encode(value))
        let text = make_cookie(config, cookie)
        response.set_cookie(text)
      }
      None => response
    }
  })
}

///|
/// Find a named cookie's value inside a `Cookie` header.
fn cookie_value(header : StringView, name : String) -> String? {
  for pair in @http.parse_request(header) {
    let (k, v) = pair
    if k == name {
      return Some(v)
    }
  }
  None
}

///|
/// Serialize the session cookie with the framework's cookie codec.
pub fn make_cookie(config : SessionConfig, value : String) -> String {
  @http.Cookie::{
    name: config.name,
    value,
    path: Some("/"),
    domain: None,
    expires: None,
    max_age: if config.max_age > 0 {
      Some(config.max_age.to_int64())
    } else {
      None
    },
    secure: config.secure,
    http_only: config.http_only,
    same_site: Some(config.same_site),
  }.to_set_cookie()
}

///|
test "sign and verify" {
  let config = SessionConfig::new(secret=@utf8.encode("0123456789abcdef"))
  let cookie = sign_cookie(config, @utf8.encode("user=ada"))
  assert_true(verify_cookie(config, cookie) is Some(_))
}

///|
test "tamper rejected" {
  let config = SessionConfig::new(secret=@utf8.encode("0123456789abcdef"))
  let cookie = sign_cookie(config, @utf8.encode("user=ada"))
  let tampered = "x" + cookie
  assert_eq(verify_cookie(config, tampered), None)
}

///|
test "different secret rejected" {
  let a = SessionConfig::new(secret=@utf8.encode("aaaaaaaaaaaaaaaa"))
  let b = SessionConfig::new(secret=@utf8.encode("bbbbbbbbbbbbbbbb"))
  let cookie = sign_cookie(a, @utf8.encode("v"))
  assert_eq(verify_cookie(b, cookie), None)
}

///|
test "payload containing dots round-trips" {
  let config = SessionConfig::new(secret=@utf8.encode("0123456789abcdef"))
  for value in ["user=a.b", "{\"v\":\"1.0\"}", "ada@example.com", "a.b.c.d"] {
    let cookie = sign_cookie(config, @utf8.encode(value))
    match verify_cookie(config, cookie) {
      Some(bytes) => assert_eq(@utf8.decode_lossy(bytes), value)
      None => fail("dotted payload should verify: " + value)
    }
  }
}
