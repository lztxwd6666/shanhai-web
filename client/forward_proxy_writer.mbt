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
  // Two line endings and the final empty line.
  guard host_line <= limits.line && request_line + host_line + 6 <= limits.head else {
    raise ClientError::BadUrl("HTTP forward request head exceeds a wire limit")
  }
  guard @http.valid_field_value(route.host) else {
    raise ClientError::BadUrl("invalid HTTP forward Host value")
  }
  let headers = @http.Headers::new()
  headers.add("Host", route.host)
  @http.encode_request_head(buf, verb, route.target, version, headers)
  route
}
