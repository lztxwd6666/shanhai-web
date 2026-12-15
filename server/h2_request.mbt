///|
/// Build the framework header map from an HTTP/2 request. `:authority` is
/// normalized to `Host` once, because the framework and guards read that name.
fn request_headers(req : @http2.StreamRequest) -> @http.Headers {
  let headers = @http.Headers::new()
  let mut cookie_count = 0
  for field in req.headers {
    // Peer input, already decoded from HPACK. A field that cannot go on the
    // wire is a malformed request, not a framework invariant: `add` aborts, and
    // an abort here would let one crafted HEADERS frame kill the process.
    if @http.valid_field_name(field.name) &&
      @http.valid_field_value(field.value) {
      headers.add_unchecked(field.name, field.value)
      if field.name == "cookie" {
        cookie_count = cookie_count + 1
      }
    }
  }
  // RFC 9113 §8.2.3: generic HTTP applications receive one Cookie field.
  // Preserve wire order and leave all other repeated fields alone.
  if cookie_count > 1 {
    headers.set("cookie", headers.get_all("cookie").join("; "))
  }
  apply_authority(headers, req.authority)
  headers
}
