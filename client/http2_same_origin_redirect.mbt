///|
/// Final response and resolved URL from an opt-in same-origin redirect chain.
pub struct Http2RedirectResult {
  url : Url
  response : @http2.ClientBufferedResponseWithTrailers
  redirects : Int32
}

///|
/// The redirect coordinator refused to issue another exchange.
#derive(Debug, Eq)
pub(all) suberror Http2RedirectError {
  InvalidHopBudget
  InvalidOrigin
  InvalidLocation
  CrossOrigin
  HopLimit
}

///|
/// Coordinate an explicitly bounded sequence of one-shot cleartext HTTP/2
/// GET exchanges. The caller supplies a fresh exchange and owns transports,
/// deadlines and cleanup. Only same-origin HTTP destinations are followed.
/// The coordinator never dials or retries. A cap of zero permits only the
/// initial exchange; greater caps are limited to 16.
pub async fn follow_http2_same_origin_redirects(
  origin : Url,
  exchange~ : async (Url) -> @http2.ClientBufferedResponseWithTrailers,
  max_hops~ : Int32,
) -> Http2RedirectResult {
  guard max_hops >= 0 && max_hops <= 16 else {
    raise Http2RedirectError::InvalidHopBudget
  }
  guard origin.scheme == "http" &&
    @http.normalize_host(origin.authority) is Some(_) else {
    raise Http2RedirectError::InvalidOrigin
  }
  // Url is publicly constructible. Ensure its routing identity agrees with
  // the authority that the callback is expected to use on the wire.
  let checked = Url::parse("http://" + origin.authority) catch {
    _ => raise Http2RedirectError::InvalidOrigin
  }
  guard checked.host == origin.host && checked.port == origin.port else {
    raise Http2RedirectError::InvalidOrigin
  }
  let mut url = origin
  let mut redirects = 0
  for ;; {
    let response = exchange(url)
    let locations = response.response.head.fields
      .filter(field => field.name == "location")
      .map(field => field.value)
    guard next_http2_redirect(
        url,
        response.response.head.status,
        locations,
        can_follow=redirects < max_hops,
      )
      is Some(next) else {
      return { url, response, redirects, }
    }
    url = next
    redirects += 1
  }
}

///|
fn next_http2_redirect(
  base : Url,
  status : Int32,
  locations : Array[String],
  can_follow~ : Bool,
) -> Url? raise Http2RedirectError {
  guard status is (301 | 302 | 303 | 307 | 308) && !locations.is_empty() else {
    return None
  }
  guard locations is [location] && !location.is_empty() else {
    raise Http2RedirectError::InvalidLocation
  }
  guard can_follow else { raise Http2RedirectError::HopLimit }
  Some(resolve_http2_same_origin_target(base, location))
}

///|
fn resolve_http2_same_origin_target(
  base : Url,
  location : String,
) -> Url raise Http2RedirectError {
  if reference_scheme(location) is Some(scheme) {
    guard @util.eq_ignore_case(scheme, base.scheme) else { raise CrossOrigin }
    guard location[scheme.length():].has_prefix("://") else {
      raise InvalidLocation
    }
  }
  let target = Url::parse(resolve_redirect(base, location)) catch {
    _ => raise InvalidLocation
  }
  guard @http.normalize_host(target.authority) is Some(_) else {
    raise InvalidLocation
  }
  guard target.scheme == base.scheme &&
    target.port == base.port &&
    @util.eq_ignore_case(target.host, base.host) else {
    raise CrossOrigin
  }
  target
}
