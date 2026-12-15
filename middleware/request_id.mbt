///|
/// Request extension read by the built-in access logger.
pub let request_id_key : String = "request-id"

///|
/// Generate a request id and set exactly one response `X-Request-Id` header.
/// The chosen id is available in request extensions. By default do not echo
/// a caller-controlled id. Enable incoming ids only behind a trusted proxy
/// that replaces this header, never for authorization.
pub fn request_id(trust_incoming~ : Bool = false) -> @web.Layer {
  @web.Layer::new("request_id", (req, next) => {
    let incoming = if trust_incoming {
      match req.inner().headers().get_all("X-Request-Id") {
        [id] if valid_request_id(id) => Some(id)
        _ => None
      }
    } else {
      None
    }
    let id = match incoming {
      Some(id) => Some(id)
      None => @util.random_token(16)
    }
    guard id is Some(id) else { return next.call_or_error(req) }
    req.extensions().set(request_id_key, id)
    next.call_or_error(req).replace_header("X-Request-Id", id)
  })
}

///|
fn valid_request_id(id : String) -> Bool {
  if id.is_empty() || id.length() > 128 {
    return false
  }
  for c in id {
    if !((c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '-' ||
      c == '_' ||
      c == '.') {
      return false
    }
  }
  true
}
