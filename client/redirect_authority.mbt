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
