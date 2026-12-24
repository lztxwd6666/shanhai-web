///|
/// RFC 3986 §5.2.2: a reference with its own authority also resolves path
/// dot segments. Leave its authority intact for the existing origin checks.
fn resolve_authority_path(
  reference : String,
  authority_start : Int32,
) -> String {
  let query = reference.find("?").unwrap_or(reference.length())
  guard reference[authority_start:query].find("/") is Some(offset) else {
    return reference
  }
  let start = authority_start + offset
  let path = reference[start:query]
  if !path.contains("/.") {
    return reference
  }
  reference[:start].to_owned() +
  remove_dot_segments(path) +
  reference[query:].to_owned()
}

///|
/// ASCII DNS spellings accepted by the verified negotiation path. Keep
/// numeric origins, IP literals and other URI host forms on their old paths.
fn client_dns_spelling(host : String) -> Bool {
  let mut letter = false
  for c in host.iter() {
    if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
      letter = true
    } else if !((c >= '0' && c <= '9') || c == '.' || c == '-') {
      return false
    }
  }
  letter
}

///|
/// The origin compares DNS names by ASCII case (RFC 9110 §4.3.1); do not
/// fold arbitrary text, trailing dots, scoped IP literals, or other hosts.
fn same_origin(a : Url, b : Url) -> Bool {
  a.scheme == b.scheme &&
  a.port == b.port &&
  (
    a.host == b.host ||
    (client_dns_spelling(a.host) && @util.eq_ignore_case(a.host, b.host))
  )
}
