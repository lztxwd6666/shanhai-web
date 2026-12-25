///|
/// Bodyless methods supported by the plain-HTTP forward head writer.
pub(all) enum HttpForwardReadMethod {
  Get
  Head
}

///|
/// Append a complete bodyless HTTP/1.1 request head to `buf`, and return
/// the matching route. The absolute target and the single Host field come
/// from the same validated destination. The proxy authority is only in the
/// returned route. No I/O is performed, and a rejected destination does not
/// change the buffer.
pub fn HttpForwardProxy::write_head(
  self : HttpForwardProxy,
  buf : @buffer.Buffer,
  read_verb : HttpForwardReadMethod,
  destination : StringView,
) -> HttpForwardRoute raise ClientError {
  self.write_head_with_auth(buf, read_verb, destination, None)
}

///|
fn HttpForwardProxy::write_head_with_auth(
  self : HttpForwardProxy,
  buf : @buffer.Buffer,
  read_verb : HttpForwardReadMethod,
  destination : StringView,
  proxy_authorization : String?,
  origin_cookie? : String,
  origin_accept? : String,
) -> HttpForwardRoute raise ClientError {
  let limits = @http.default_limits
  // Bound the input before constructing the normalized target.
  guard destination.length() <= limits.head else {
    raise ClientError::BadUrl("HTTP forward destination exceeds the head limit")
  }
  let route = self.plan(destination)
  let verb : @http.Method = match read_verb {
    Get => @http.Get
    Head => @http.Head
  }
  let version = @http.Http11
  // The planner accepts visible ASCII only, so these lengths are wire bytes.
  let host_line = "Host: ".length() + route.host.length()
  let request_line = verb.text().length() +
    route.target.length() +
    version.text().length() +
    2
  let auth_line = match proxy_authorization {
    Some(value) => {
      guard !value.is_empty() &&
        @http.valid_field_value(value) &&
        value.length() <= 1024 else {
        raise ClientError::BadUrl("invalid proxy authorization value")
      }
      let line = "Proxy-Authorization: ".length() + value.length()
      guard line <= limits.line else {
        raise ClientError::BadUrl("proxy authorization exceeds a wire limit")
      }
      line + 2
    }
    None => 0
  }
  let cookie_line = match origin_cookie {
    Some(value) => {
      guard mux_cookie_eligible(Some(value)) else {
        raise ClientError::BadUrl("invalid origin cookie value")
      }
      let line = "Cookie: ".length() + @utf8.encode(value).length()
      guard line <= limits.line else {
        raise ClientError::BadUrl("origin cookie exceeds a wire limit")
      }
      line + 2
    }
    None => 0
  }
  let accept_line = match origin_accept {
    Some(value) => {
      guard https2_valid_accept(value) else {
        raise ClientError::BadUrl("invalid origin Accept value")
      }
      let line = "Accept: ".length() + value.length()
      guard line <= limits.line else {
        raise ClientError::BadUrl("origin Accept exceeds a wire limit")
      }
      line + 2
    }
    None => 0
  }
  // Two line endings and the final empty line.
  guard host_line <= limits.line &&
    request_line + host_line + auth_line + cookie_line + accept_line + 6 <=
    limits.head else {
    raise ClientError::BadUrl("HTTP forward request head exceeds a wire limit")
  }
  guard @http.valid_field_value(route.host) else {
    raise ClientError::BadUrl("invalid HTTP forward Host value")
  }
  let headers = @http.Headers::new()
  headers.add("Host", route.host)
  if proxy_authorization is Some(value) {
    headers.add("Proxy-Authorization", value)
  }
  if origin_cookie is Some(value) {
    headers.add("Cookie", value)
  }
  if origin_accept is Some(value) {
    headers.add("Accept", value)
  }
  @http.encode_request_head(buf, verb, route.target, version, headers)
  route
}
