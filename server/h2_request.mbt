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

///|
/// HTTP/2 currently buffers the body under the matched route's cap.
/// A streaming handler reads that buffer in chunks of its chosen size.
fn h2_buffered_payload(body : Bytes, cap : Int64) -> @web.Payload {
  let offset = Ref(0)
  @web.Payload::new(
    read=fn(max_len) {
      let start = offset.val
      let left = body.length() - start
      if left == 0 {
        None
      } else {
        let count = if max_len < 0 { 0 } else { max_len }
        let end = start + (if count < left { count } else { left })
        offset.val = end
        Some(body[start:end].to_owned())
      }
    },
    remaining=Some(body.length().to_int64()),
    limit=Some(cap),
  )
}
