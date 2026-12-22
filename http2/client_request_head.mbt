///|
/// Encode a bodyless GET, HEAD, OPTIONS, or DELETE, or a buffered POST, PUT, or PATCH request head.
/// POST, PUT and PATCH require one Content-Length exactly matching its buffered body.
/// A nonempty upload body must be sent separately in DATA frames.
/// Supply the parsed origin scheme and authority explicitly. Request targets
/// must be origin-form; Host is represented by the supplied :authority.
/// This helper does not allocate stream IDs or send anything.
pub fn encode_client_request_head(
  stream_id : Int32,
  request : @http.Request,
  scheme~ : String,
  authority~ : String,
) -> Bytes raise FrameError {
  guard stream_id > 0 && (stream_id & 1) == 1 else {
    raise Malformed("expected a client stream ID")
  }
  let verb = request.verb()
  let body_length = request.body().length()
  let has_upload = verb is (@http.Post | @http.Put | @http.Patch)
  if has_upload {
    guard request.headers().get_all("content-length") is [length] &&
      length == body_length.to_string() else {
      raise Malformed("POST, PUT or PATCH requires matching Content-Length")
    }
  } else {
    guard verb is (@http.Get | @http.Head | @http.Options | @http.Delete) &&
      body_length == 0 else {
      raise Malformed(
        "expected bodyless GET, HEAD, OPTIONS, DELETE or buffered POST, PUT, PATCH",
      )
    }
  }
  let target = request.target()
  guard (scheme == "http" || scheme == "https") &&
    @http.normalize_host(authority) is Some(_) &&
    target.has_prefix("/") &&
    !target.contains("#") else {
    raise Malformed("expected an HTTP origin and origin-form target")
  }
  for c in target {
    guard c.to_int() > 0x20 && c.to_int() < 0x7f else {
      raise Malformed("expected an encoded request target")
    }
  }
  let fields = [
    Field::{ name: ":method", value: verb.text(), },
    { name: ":scheme", value: scheme, },
    { name: ":authority", value: authority, },
    { name: ":path", value: target, },
  ]
  let mut unsupported = false
  request
  .headers()
  .each((name, value) => {
    let name = @util.to_lower(name)
    let value = @http.trim_field_ows(value).to_owned()
    match name {
      "host" => ()
      "connection"
      | "keep-alive"
      | "proxy-connection"
      | "transfer-encoding"
      | "upgrade"
      | "te"
      | "trailer"
      | "expect" => unsupported = true
      "content-length" if !has_upload && value != "0" => unsupported = true
      _ =>
        if @http.valid_field_name(name) && @http.valid_field_value(value) {
          fields.push({ name, value, })
        } else {
          unsupported = true
        }
    }
  })
  guard !unsupported else { raise Malformed("unsupported request field") }
  encode_field_block(stream_id, fields, end_stream=body_length == 0)
}
