///|
/// The authority of a request names the target, whatever the `Host` field says.
///
/// RFC 9113 §8.3.1: when a request carries `:authority`, it decides the
/// target and the `Host` field must not. RFC 9112 §3.2.2 says the same for
/// the absolute-form target of HTTP/1.1. One mapping for both, so a request
/// cannot mean one host on one protocol and another on the next — the
/// disagreement between a proxy and the origin is a host-confusion and
/// cache-poisoning primitive.
///
/// An empty authority changes nothing: a request without a usable authority
/// keeps the `Host` field it came with.
fn apply_authority(headers : @http.Headers, authority : String?) -> Unit {
  match authority {
    Some(value) =>
      // `:authority` is peer input: `set` aborts on an invalid value, and one
      // crafted request must not kill the process. A value that cannot go on
      // the wire is dropped; the request then names no host, which the route
      // layer answers as a miss rather than serving the wrong virtual host.
      if value.length() > 0 && @http.valid_field_value(value) {
        headers.set("Host", value)
      }
    None => ()
  }
}
