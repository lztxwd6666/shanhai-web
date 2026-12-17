///|
/// Encode the HTTP/2 client connection preface and its initial SETTINGS frame
/// (RFC 9113 §3.4). The client advertises that it does not accept server push.
/// Callers must establish HTTP/2 separately and process the peer's SETTINGS;
/// this function only produces the first application bytes.
pub fn client_start_bytes() -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(client_preface())
  let settings = encode_settings([{ id: setting_enable_push(), value: 0, }])
  encode_frame(out, Settings, 0, 0, settings)
  out.to_bytes()
}
