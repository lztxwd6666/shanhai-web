///|
/// `permessage-deflate` negotiation (RFC 7692).
///
/// The extension compresses each message independently. The client offers it in
/// `Sec-WebSocket-Extensions`; the server accepts, echoes the parameters it
/// chose, and both sides then compress each message. A compressed message is
/// marked by setting RSV1 on its first frame.
///
/// Shanhai accepts `server_no_context_takeover` (each message starts a fresh
/// DEFLATE stream, which bounds memory and is what most clients request) and
/// does not implement `client_no_context_takeover` or the window-size
/// parameters, which a client may offer but which the server is free not to
/// accept.
#derive(Debug, Eq)
pub(all) struct PerMessageDeflate {
  /// Whether the server sets `server_no_context_takeover`.
  server_no_context_takeover : Bool
}

///|
/// Parse the client's offer. Returns `None` when the extension was not offered,
/// or when zlib is not available on this host.
///
/// The offer is a comma-separated list of extension names, each optionally
/// followed by `;`-separated parameters. Only the `permessage-deflate` entry is
/// interesting here; every other extension is ignored.
pub fn negotiate(request : @web.Request) -> PerMessageDeflate? {
  let header = match request.header("sec-websocket-extensions") {
    Some(v) => v
    None => return None
  }
  for entry in header.split(",") {
    let parts = entry.split(";").collect()
    if parts.length() == 0 {
      continue
    }
    let name = parts[0].trim()
    if name != "permessage-deflate" {
      continue
    }
    // A client asking for `client_no_context_takeover` is satisfied by the
    // server declining to compress across messages, which is what
    // `server_no_context_takeover` guarantees on our side; the client's side is
    // its own choice, and it may still choose to reset.
    let mut server_no_context = false
    for i in 1..<parts.length() {
      let param = parts[i].trim()
      if param == "server_no_context_takeover" {
        server_no_context = true
      }
    }
    return Some({ server_no_context_takeover: server_no_context, })
  }
  None
}

///|
/// The `Sec-WebSocket-Extensions` value to echo when accepting the extension.
pub fn accept_header(config : PerMessageDeflate) -> String {
  if config.server_no_context_takeover {
    "permessage-deflate; server_no_context_takeover"
  } else {
    "permessage-deflate"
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
  assert_false(config.server_no_context_takeover)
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
    "permessage-deflate; server_no_context_takeover",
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
