///|
/// Opt-in HTTP Basic authentication for TLS-protected deployments only.
/// The application is responsible for ensuring TLS reaches the client and
/// for verifying the supplied user and password. The layer copies only an
/// accepted identity to request extensions; it never logs credentials.
/// The challenge advertises UTF-8; decoded strings are passed to the verifier
/// without case folding or Unicode normalization. Returns None for a realm
/// that is empty or contains non-printable ASCII, quotes, or backslashes.
pub fn basic_auth(
  realm~ : String,
  verify~ : (String, String) -> String?,
  key~ : String = "identity",
) -> @web.Layer? {
  guard !realm.is_empty() else { return None }
  for ch in realm {
    if ch < ' ' || ch > '~' || ch == '"' || ch == '\\' {
      return None
    }
  }
  let challenge = "Basic realm=\"" + realm + "\", charset=\"UTF-8\""
  Some(
    @web.Layer::new("basic_auth", (req, next) => {
      let values = req.inner().headers().get_all("Authorization")
      guard values is [header] &&
        basic_credentials(header) is Some((user, password)) &&
        verify(user, password) is Some(name) else {
        return @web.Response::text("unauthorized")
          .status(401)
          .header("WWW-Authenticate", challenge)
      }
      req.extensions().set(key, name)
      next.call_or_error(req)
    }),
  )
}

///|
fn basic_credentials(header : String) -> (String, String)? {
  guard header.length() > 6 && @util.to_lower(header[:6]) == "basic " else {
    return None
  }
  let encoded = @http.trim_field_ows(header[6:])
  let decoded = @base64.decode(encoded, ignore_whitespace=false) catch {
    _ => return None
  }
  let canonical = @base64.encode(decoded, padding=true)
  guard canonical[:] == encoded else { return None }
  let text = @utf8.decode(decoded) catch { _ => return None }
  for ch in text {
    if ch < ' ' || ch.to_int() == 0x7f {
      return None
    }
  }
  guard text.find(":") is Some(colon) else { return None }
  Some((text[:colon].to_owned(), text[colon + 1:].to_owned()))
}
