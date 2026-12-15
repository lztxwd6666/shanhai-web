///|
/// `permessage-deflate` negotiation (RFC 7692).
///
/// The extension compresses each message independently. The client offers it in
/// `Sec-WebSocket-Extensions`; the server accepts, echoes the parameters it
/// chose, and both sides then compress each message. A compressed message is
/// marked by setting RSV1 on its first frame.
///
/// Both directions start a fresh DEFLATE stream for each message. Requesting
/// `client_no_context_takeover` is essential: otherwise the client may send
/// back-references to an earlier message (RFC 7692 §§7.1.1, 7.2.2).
#derive(Debug, Eq)
pub(all) struct PerMessageDeflate {
  /// Whether the server sets `server_no_context_takeover`.
  server_no_context_takeover : Bool
}

///|
/// Choose the first supported offer, across all extension fields (RFC 6455
/// §11.3.2). A declined offer does not preclude a later alternative.
pub fn negotiate(request : @web.Request) -> PerMessageDeflate? {
  for header in request.inner().headers().get_all("sec-websocket-extensions") {
    for entry in header.split(",") {
      if supports_deflate(entry) && @deflate.available() {
        return Some({ server_no_context_takeover: true, })
      }
    }
  }
  None
}

///|
/// RFC 7692 §7.1: decline unknown, repeated, invalid or unsupported parameters.
/// We cannot promise a smaller server window. A client's own window limit is
/// only a hint, so validate it but leave the client's choice unrestricted.
fn supports_deflate(entry : StringView) -> Bool {
  let parts = entry.split(";").collect()
  if parts.is_empty() || parts[0].trim() != "permessage-deflate" {
    return false
  }
  let mut server_reset = false
  let mut client_reset = false
  let mut client_window = false
  for i in 1..<parts.length() {
    let param = parts[i].trim()
    if param == "server_no_context_takeover" && !server_reset {
      server_reset = true
    } else if param == "client_no_context_takeover" && !client_reset {
      client_reset = true
    } else if !client_window && valid_client_window(param) {
      client_window = true
    } else {
      return false
    }
  }
  true
}

///|
/// The optional integer is 8 through 15, without a leading zero. RFC 6455
/// §9.1 permits extension tokens to be quoted.
fn valid_client_window(param : StringView) -> Bool {
  let pair = param.split("=").collect()
  if pair.is_empty() || pair[0].trim() != "client_max_window_bits" {
    return false
  }
  if pair.length() == 1 {
    return true
  }
  if pair.length() != 2 {
    return false
  }
  let value = pair[1].trim()
  let bits = if value.length() >= 2 &&
    value.has_prefix("\"") &&
    value.has_suffix("\"") {
    value[1:value.length() - 1]
  } else {
    value
  }
  match bits {
    "8" | "9" | "10" | "11" | "12" | "13" | "14" | "15" => true
    _ => false
  }
}

///|
/// The extension response always requires a fresh client compression window.
pub fn accept_header(config : PerMessageDeflate) -> String {
  if config.server_no_context_takeover {
    "permessage-deflate; server_no_context_takeover; client_no_context_takeover"
  } else {
    "permessage-deflate; client_no_context_takeover"
  }
}

///|
/// Compress one application message for the wire.
///
/// A message that does not get smaller is sent uncompressed, which the RFC
/// allows: the receiver distinguishes the two by RSV1.
pub fn compress_message(
  data : BytesView,
  config~ : PerMessageDeflate,
) -> Bytes? {
  ignore(config)
  let compressed = @deflate.compress(data) catch { _ => return None }
  let stripped = strip_tail(compressed)
  if stripped.length() >= data.length() {
    None
  } else {
    Some(stripped)
  }
}

///|
pub fn decompress_message(data : BytesView, max_out~ : Int32) -> Bytes? {
  let restored = @deflate.decompress_ws(data, max_out~) catch {
    _ => return None
  }
  Some(restored)
}

///|
/// RFC 7692 §7.2.1: the sender strips the trailing `00 00 ff ff` (the empty
/// stored block) from the DEFLATE stream before framing.
fn strip_tail(data : Bytes) -> Bytes {
  if data.length() >= 4 &&
    data[data.length() - 4] == b'\x00' &&
    data[data.length() - 3] == b'\x00' &&
    data[data.length() - 2] == b'\xff' &&
    data[data.length() - 1] == b'\xff' {
    data[:data.length() - 4].to_owned()
  } else {
    data
  }
}

///|
test "negotiate accepts permessage-deflate" {
  let h = @http.Headers::new()
  h.add(
    "Sec-WebSocket-Extensions", "permessage-deflate; client_max_window_bits",
  )
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/chat",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let config = match negotiate(req) {
    Some(c) => c
    None => fail("not negotiated")
  }
  assert_true(config.server_no_context_takeover)
}

///|
test "negotiate honours server_no_context_takeover" {
  let h = @http.Headers::new()
  h.add(
    "Sec-WebSocket-Extensions", "permessage-deflate; server_no_context_takeover",
  )
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/chat",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let config = match negotiate(req) {
    Some(c) => c
    None => fail("not negotiated")
  }
  assert_true(config.server_no_context_takeover)
  assert_eq(
    accept_header(config),
    "permessage-deflate; server_no_context_takeover; client_no_context_takeover",
  )
}

///|
test "negotiate ignores an unknown extension" {
  let h = @http.Headers::new()
  h.add("Sec-WebSocket-Extensions", "x-webkit-deflate-frame")
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/chat",
      version=Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  assert_eq(negotiate(req), None)
}

///|
test "a compressible message is compressed and marked" {
  let config : PerMessageDeflate = { server_no_context_takeover: true, }
  let text = @utf8.encode("hello hello hello hello hello hello hello")
  let compressed = compress_message(text, config~)
  let payload = match compressed {
    Some(p) => p
    None => fail("small message was not compressed")
  }
  assert_true(payload.length() < text.length())
  let restored = decompress_message(payload, max_out=1024)
  assert_eq(restored, Some(text))
}

///|
test "an incompressible message is sent as-is" {
  let config : PerMessageDeflate = { server_no_context_takeover: true, }
  // A single random-looking byte cannot shrink.
  assert_eq(compress_message(b"x", config~), None)
}
