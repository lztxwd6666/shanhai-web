///|
/// RFC 9110 §7.6.1 connection options name additional hop-specific fields.
/// The response is application-owned; read every Connection field before
/// the HTTP/2 or HTTP/3 encoder drops it, without mutating the response.
fn response_hop_names(headers : @http.Headers) -> Set[String]? {
  guard headers.contains("Connection") else { return None }
  let names : Set[String] = Set([])
  for field in headers.get_all("Connection") {
    for part in field.split(",") {
      let name = @http.trim_field_ows(part)
      if @http.is_token(name) {
        names.insert(@util.to_lower(name))
      }
    }
  }
  if names.is_empty() {
    None
  } else {
    Some(names)
  }
}

///|
/// Connection options cannot legitimately nominate end-to-end metadata.
/// Keep framing and the encoders' existing Date/cookie ownership separate
/// from the application's nominated hop fields.
fn is_nominated_response_hop(name : String, names : Set[String]?) -> Bool {
  guard names is Some(names) else { return false }
  let lower = @util.to_lower(name)
  match lower {
    "content-length" | "date" | "set-cookie" => false
    _ => names.contains(lower)
  }
}
