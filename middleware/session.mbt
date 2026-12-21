///|
/// The extension key a handler reads the session payload from.
///
/// Both session backends expose the payload under the same key, so a handler
/// written against one keeps working with the other. They are *not*
/// interchangeable at the wire: `session` signs the value into the cookie and
/// `session_store` keeps it in a cache behind an opaque id, so the two use
/// different cookie names and must not be mounted together.
pub const SESSION_KEY : String = "session"

///|
/// The extension key a handler writes a new session payload to.
pub const SESSION_NEW_KEY : String = "session-new"

///|
/// The extension key a handler reads the id of the session it was loaded
/// from.
///
/// Set by `session_store` only, and only when the presented cookie carried a
/// well-formed id that resolved to a live session record. The signed
/// `session` backend never sets it: a signed cookie has no id to name.
///
/// The value is the id this request was loaded under, not the id a write
/// creates. A handler that also sets `SESSION_NEW_KEY` rotates the id on the
/// way out and deletes the record this key points to, so the exposed id goes
/// stale and must not be used to index the session the same request wrote.
///
/// It is a bearer-equivalent credential. Never log it, never serialize it.
/// Per-user session lists belong to the application, keyed by an application
/// login id kept inside the opaque payload (it survives the rotation).
pub const SESSION_ID_KEY : String = "session-id"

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
/// Set the server-enforced lifetime in seconds; `0` means no server-side
/// expiry (a browser-session cookie). Negative values are invalid and fail
/// closed at verification rather than silently disabling expiry.
pub fn SessionConfig::max_age(
  self : SessionConfig,
  seconds : Int32,
) -> SessionConfig {
  { ..self, max_age: seconds, }
}

///|
/// How far a cookie's issue time may run ahead of this host's clock before it
/// is rejected. Some skew is normal between a cookie minted moments ago on
/// another node and a clock that has not stepped yet.
const MAX_CLOCK_SKEW_S : Int64 = 300L

///|
/// Serialize a session value as `issue.expiry.payload.signature`.
///
/// The signature is HMAC-SHA256 over `issue.expiry.payload`, rendered as hex.
/// The issue time lets a verifier reject a cookie minted in the future; the
/// expiry is enforced server-side, unlike the cookie's `Max-Age` attribute,
/// which a client can ignore.
///
/// This is a *signed*, not encrypted, cookie: the payload is visible to the
/// client, so the value must not contain secrets.
pub fn sign_cookie(config : SessionConfig, value : BytesView) -> String {
  sign_cookie_at(config, value, @util.now_secs())
}

///|
/// `sign_cookie` with an explicit clock, for tests and for a caller that
/// already has the current time.
pub fn sign_cookie_at(
  config : SessionConfig,
  value : BytesView,
  now_s : Int64,
) -> String {
  let expiry = if config.max_age > 0 {
    now_s + config.max_age.to_int64()
  } else {
    0L
  }
  let signed = now_s.to_string() +
    "." +
    expiry.to_string() +
    "." +
    @percent.encode_bytes(value)
  let mac = @util.hmac_sha256(config.secret, @utf8.encode(signed))
  signed + "." + @util.hex(mac)
}

///|
/// Parse an epoch-second integer, returning `None` rather than raising.
fn parse_secs(text : StringView) -> Int64? {
  Some(@string.parse_int64(text)) catch {
    _ => None
  }
}

///|
/// Verify and extract a signed cookie value, enforcing its expiry.
///
/// The layout is `issue.expiry.payload.signature`: the first two dots delimit
/// the timestamps, the last dot precedes the hex signature. The payload itself
/// may contain dots (`.` is unreserved and is not percent-escaped).
pub fn verify_cookie(config : SessionConfig, raw : StringView) -> Bytes? {
  verify_cookie_at(config, raw, @util.now_secs())
}

///|
/// `verify_cookie` with an explicit clock, for tests.
pub fn verify_cookie_at(
  config : SessionConfig,
  raw : StringView,
  now_s : Int64,
) -> Bytes? {
  if config.max_age < 0 {
    return None
  }
  let first = match raw.find(".") {
    Some(i) => i
    None => return None
  }
  let after_first = raw[first + 1:]
  let second_rel = match after_first.find(".") {
    Some(i) => i
    None => return None
  }
  let second = first + 1 + second_rel
  let last = match raw.rev_find(".") {
    Some(i) => i
    None => return None
  }
  guard first < second && second < last else { return None }
  let issued = match parse_secs(raw[:first]) {
    Some(v) => v
    None => return None
  }
  let expiry = match parse_secs(raw[first + 1:second]) {
    Some(v) => v
    None => return None
  }
  // With a positive configured lifetime, a cookie minted without expiry
  // (max_age=0 under the same secret) must not bypass the new lifetime.
  if config.max_age > 0 && expiry <= 0 {
    return None
  }
  // An expiry of 0 means "no server-side limit" (a browser-session cookie).
  if expiry > 0 && now_s > expiry {
    return None
  }
  if issued > now_s + MAX_CLOCK_SKEW_S {
    return None
  }
  let signed = raw[:last]
  let expected = @util.hex(
    @util.hmac_sha256(config.secret, @utf8.encode(signed)),
  )
  let sig_text = raw[last + 1:]
  if expected.length() != sig_text.length() {
    return None
  }
  // Compare hex text in constant time.
  if !@util.constant_time_eq(@utf8.encode(sig_text), @utf8.encode(expected)) {
    return None
  }
  let payload = @percent.decode_to_bytes(raw[second + 1:last]) catch {
    _ => return None
  }
  Some(payload)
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
