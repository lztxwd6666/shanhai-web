///|
/// Protocol detection on a plaintext connection.
///
/// Shanhai serves HTTP/1.x and HTTP/2-with-prior-knowledge on the same port. The
/// two are distinguishable by the first bytes a client sends: the HTTP/2
/// connection preface begins `PRI * HTTP/2.0`, whose first token is not a valid
/// HTTP/1.x method. Detection reads until it can decide, then hands the bytes
/// back so the chosen driver sees the stream from byte zero.

///|
/// The HTTP/2 client connection preface (RFC 9113 §3.4).
///
/// The whole 24-byte preface is compared, not just the `PRI * HTTP/2.0`
/// request-line lookalike. The HTTP/2 state machine refuses to start until it
/// has all 24 bytes, so handing it a 14-byte prefix makes `next()` return
/// "incomplete" forever.
pub let preface_prefix : String = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"

///|
/// Read from the transport until the protocol is decided or the peer closes.
///
/// Returns `(is_h2, bytes_read)`. A read is bounded by the preface length, so a
/// peer that sends nothing useful cannot make this allocate more than 24 bytes.
/// Every byte read is returned, whether the answer is h2 or HTTP/1.x, so the
/// chosen driver sees the stream from byte zero.
pub async fn sniff_h2(transport : &Transport) -> (Bool, Bytes) {
  let preface = @utf8.encode(preface_prefix)
  let out = @buffer.Buffer(capacity=preface.length())
  for ;; {
    if out.length() >= preface.length() {
      return (true, out.to_bytes())
    }
    let chunk = transport.read_some(max_len=preface.length() - out.length()) catch {
      _ => return (false, out.to_bytes())
    }
    match chunk {
      None => return (false, out.to_bytes())
      Some(data) =>
        if data.length() == 0 {
          return (false, out.to_bytes())
        } else {
          // Compare the new bytes as they arrive: a mismatch that is not a
          // prefix of the preface means HTTP/1.x, and reading further would be
          // wasted. The bytes already accepted are in `out`; only the rest of
          // this chunk is appended, or the stream would repeat its prefix.
          let mut j = 0
          while j < data.length() {
            let at = out.length()
            if at >= preface.length() || data[j] != preface[at] {
              out.write_bytesview(data[j:])
              return (false, out.to_bytes())
            }
            out.write_byte(data[j])
            j = j + 1
          }
        }
    }
  }
}

///|
/// Whether `data` is a prefix of the HTTP/2 client preface.
pub fn is_h2_preface(data : Bytes) -> Bool {
  let preface = @utf8.encode(preface_prefix)
  if data.length() > preface.length() {
    return false
  }
  let mut i = 0
  while i < data.length() {
    if data[i] != preface[i] {
      return false
    }
    i = i + 1
  }
  true
}
