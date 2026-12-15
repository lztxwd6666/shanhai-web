///|
/// Turn decoded fields into a request, enforcing the HTTP/2 header rules:
/// pseudo-headers first, no uppercase names, no connection-specific headers.
fn build_request(
  stream_id : Int32,
  fields : Array[Field],
  _flags : Int32,
) -> StreamRequest? {
  let mut verb_text = ""
  let mut target = ""
  let mut scheme = ""
  let mut authority : String? = None
  let regular = []
  let mut seen_regular = false
  let mut size = 0
  for field in fields {
    size = size + field.name.length() + field.value.length() + 32
    if size > max_header_list_size {
      return None
    }
    let name = field.name
    if name.length() == 0 {
      return None
    }
    if name[0] == ':' {
      if seen_regular {
        return None
      }
      match name {
        ":method" => verb_text = field.value
        ":path" => target = field.value
        ":scheme" => scheme = field.value
        ":authority" => authority = Some(field.value)
        _ => return None
      }
    } else {
      seen_regular = true
      guard regular_request_name(name) else { return None }
      regular.push(field)
    }
  }
  if verb_text.length() == 0 || target.length() == 0 {
    return None
  }
  if scheme.length() == 0 {
    return None
  }
  // CONNECT carries no :path; it is a proxy feature Shanhai does not serve.
  if verb_text == "CONNECT" {
    return None
  }
  Some({
    stream_id,
    verb: verb_text,
    target,
    scheme,
    authority,
    headers: regular,
    has_body: (_flags & flag_end_stream()) == 0,
  })
}

///|
/// Regular fields in both sections have lowercase names and no connection
/// metadata. Pseudo-headers are never regular fields.
fn regular_request_name(name : String) -> Bool {
  for c in name {
    if (c >= 'A' && c <= 'Z') || c == ':' {
      return false
    }
  }
  match name {
    ""
    | "connection"
    | "keep-alive"
    | "proxy-connection"
    | "transfer-encoding"
    | "upgrade" => false
    _ => true
  }
}

///|
/// Trailers have a separate field-list budget and cannot contain pseudo-fields.
fn valid_trailers(fields : Array[Field]) -> Bool {
  let mut size = 0
  for field in fields {
    size = size + field.name.length() + field.value.length() + 32
    guard size <= max_header_list_size &&
      regular_request_name(field.name) &&
      @http.valid_field_name(field.name) &&
      @http.valid_field_value(field.value) &&
      @http.trim_field_ows(field.value).length() == field.value.length() else {
      return false
    }
  }
  true
}
