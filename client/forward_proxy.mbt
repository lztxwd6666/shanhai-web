///|
/// A validated proxy address for forwarding plain HTTP requests.
/// This holds no connection and never changes a `Client`'s transport.
pub struct HttpForwardProxy {
  authority : String
}

///|
/// A plain HTTP route for a forward-proxy transport. The proxy is the peer
/// to dial; the Host field and absolute-form target describe the destination.
pub(all) struct HttpForwardRoute {
  /// The proxy's authority, omitting its default port 80.
  proxy_authority : String
  /// The destination's Host field value, not the proxy authority.
  host : String
  /// The destination in absolute form, without a URL fragment.
  target : String
}

///|
/// Parse an explicit `http://host[:port]` proxy address. An optional root
/// slash is accepted; paths, query strings, fragments and userinfo are not.
pub fn HttpForwardProxy::parse(
  endpoint : StringView,
) -> HttpForwardProxy raise ClientError {
  let message = "expected an HTTP proxy address without a path, query, fragment or userinfo"
  guard endpoint.find("://") is Some(scheme_end) else {
    raise ClientError::BadUrl(message)
  }
  let remainder = endpoint[scheme_end + 3:]
  let authority = if remainder.has_suffix("/") {
    remainder[:remainder.length() - 1]
  } else {
    remainder
  }
  guard @http.normalize_host(authority) is Some(_) else {
    raise ClientError::BadUrl(message)
  }
  let url = plain_forward_url(endpoint, message)
  { authority: url.authority, }
}

///|
/// Prepare a plain HTTP route without dialing either authority. HTTPS is
/// rejected rather than changing how the destination is reached.
pub fn HttpForwardProxy::plan(
  self : HttpForwardProxy,
  destination : StringView,
) -> HttpForwardRoute raise ClientError {
  let url = plain_forward_url(
    destination, "expected a valid plain HTTP destination",
  )
  let target = url.to_string()
  for unit in target.code_units() {
    guard unit >= 0x21 && unit <= 0x7E else {
      raise ClientError::BadUrl("expected a visible ASCII HTTP request target")
    }
  }
  { proxy_authority: self.authority, host: url.authority, target, }
}

///|
fn plain_forward_url(
  text : StringView,
  message : String,
) -> Url raise ClientError {
  let url = Url::parse(text) catch { _ => raise ClientError::BadUrl(message) }
  guard url.scheme == "http" &&
    url.port > 0 &&
    url.port <= 65535 &&
    @http.normalize_host(url.authority) is Some(_) else {
    raise ClientError::BadUrl(message)
  }
  url
}
