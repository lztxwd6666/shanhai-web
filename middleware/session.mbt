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
pub fn verify_cookie(config : SessionConfig, raw : StringView) -> Bytes? {
  let dot = match raw.find(".") {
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
            req.extensions().set("session", @utf8.decode_lossy(value))
          None => ()
        }
      None => ()
    }
    let response = next.call_or_error(req)
    match req.extensions().get("session-new") {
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
  for part in header.split(";") {
    let text = part.trim()
    let eq = match text.find("=") {
      Some(i) => i
      None => continue
    }
    if text[:eq] == name {
      return Some(text[eq + 1:].to_owned())
    }
  }
  None
}

///|
pub fn make_cookie(config : SessionConfig, value : String) -> String {
  let out = @buffer.Buffer()
  out.write_string_utf8(config.name)
  out.write_string_utf8("=")
  out.write_string_utf8(value)
  out.write_string_utf8("; Path=/")
  out.write_string_utf8("; SameSite=")
  out.write_string_utf8(config.same_site)
  if config.http_only {
    out.write_string_utf8("; HttpOnly")
  }
  if config.secure {
    out.write_string_utf8("; Secure")
  }
  if config.max_age > 0 {
    out.write_string_utf8("; Max-Age=")
    out.write_string_utf8(config.max_age.to_string())
  }
  @utf8.decode_lossy(out.to_bytes())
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
