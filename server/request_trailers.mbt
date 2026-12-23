///|
/// The caller explicitly declares exactly the custom metadata it expects to
/// send. Bounds below apply only to this opt-in snapshot, not wire parsing.
fn requested_trailer_names(headers : @http.Headers) -> Array[String]? {
  let names : Array[String] = []
  for declaration in headers.get_all("trailer") {
    // Bound input before splitting, independently of the protocol head cap.
    guard declaration.length() <= 528 else { return None }
    for part in declaration.split(",") {
      let name = @util.to_lower(@http.trim_field_ows(part))
      guard name.length() > 2 &&
        name.length() <= 64 &&
        name.has_prefix("x-") &&
        @http.valid_field_name(name) &&
        names.length() < 8 &&
        !names.contains(name) else {
        return None
      }
      names.push(name)
    }
  }
  if names.is_empty() {
    None
  } else {
    Some(names)
  }
}

///|
fn collect_request_trailers(
  names : Array[String],
  fields : Array[(String, String)],
) -> Array[(String, String)]? {
  guard fields.length() == names.length() else { return None }
  let completed : Map[String, String] = Map([])
  for field in fields {
    let (name, value) = field
    guard name.length() <= 64 &&
      value.length() <= 256 &&
      value.iter().all(ch => ch >= ' ' && ch <= '~') &&
      !value.has_prefix(" ") &&
      !value.has_suffix(" ") else {
      return None
    }
    let key = @util.to_lower(name)
    guard names.contains(key) && !completed.contains(key) else { return None }
    completed[key] = value
  }
  Some(names.map(name => (name, completed[name])))
}

///|
/// Decode only the already-delimited and bounded H1 terminal section. Do
/// not change legacy wire handling if a section is not eligible for capture.
fn collect_h1_request_trailers(
  names : Array[String],
  raw : BytesView,
) -> Array[(String, String)]? {
  let text = @utf8.decode(raw) catch { _ => return None }
  let fields = []
  for line in text.split("\r\n") {
    if line.is_empty() {
      continue
    }
    guard fields.length() < names.length() &&
      line.split_once(":") is Some((name, raw_value)) else {
      return None
    }
    let value = @http.trim_field_ows(raw_value)
    fields.push((name.to_owned(), value.to_owned()))
  }
  collect_request_trailers(names, fields)
}

///|
/// A mismatching length cannot attest to a complete body even if the legacy
/// HTTP/2 or HTTP/3 buffered dispatch still handles it as before.
fn request_trailer_length_matches(
  headers : @http.Headers,
  bytes : Int64,
) -> Bool {
  if !headers.contains("content-length") {
    return true
  }
  let framing = @http.framing_of(headers, is_request=true) catch {
    _ => return false
  }
  match framing {
    @http.Length(expected) => bytes == expected
    @http.Framing::None => bytes == 0L
    _ => false
  }
}
