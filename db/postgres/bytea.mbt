///|
/// Decode server output, not SQL literal syntax. A malformed payload must
/// stay Text; in particular, never retry an invalid hex prefix as escape.
fn decode_bytea(text : String) -> Bytes? {
  let bytes = @utf8.encode(text)
  if bytes.length() >= 2 && bytes[0] == b'\\' && bytes[1] == b'x' {
    decode_bytea_hex(bytes)
  } else {
    decode_bytea_escape(bytes)
  }
}

///|
/// The server's hex form is contiguous pairs of hexadecimal digits.
fn decode_bytea_hex(bytes : Bytes) -> Bytes? {
  let out = @buffer.Buffer()
  let mut i = 2
  while i + 1 < bytes.length() {
    guard hex_digit(bytes[i]) is Some(hi) else { return None }
    guard hex_digit(bytes[i + 1]) is Some(lo) else { return None }
    out.write_byte(((hi << 4) | lo).to_byte())
    i = i + 2
  }
  guard i == bytes.length() else { return None }
  Some(out.to_bytes())
}

///|
/// Hex value of one ASCII digit, or None.
fn hex_digit(c : Byte) -> Int32? {
  if c >= b'0' && c <= b'9' {
    Some((c - b'0').to_int())
  } else if c >= b'a' && c <= b'f' {
    Some((c - b'a').to_int() + 10)
  } else if c >= b'A' && c <= b'F' {
    Some((c - b'A').to_int() + 10)
  } else {
    None
  }
}

///|
/// Escape output contains printable ASCII, a doubled backslash, or an
/// octet in backslash plus three octal digits.
fn decode_bytea_escape(bytes : Bytes) -> Bytes? {
  let out = @buffer.Buffer()
  let mut i = 0
  while i < bytes.length() {
    let byte = bytes[i]
    if byte != b'\\' {
      guard byte >= b' ' && byte <= b'~' else { return None }
      out.write_byte(byte)
      i = i + 1
    } else if i + 1 < bytes.length() && bytes[i + 1] == b'\\' {
      out.write_byte(b'\\')
      i = i + 2
    } else {
      guard i + 3 < bytes.length() else { return None }
      guard octal_byte(bytes[i + 1], bytes[i + 2], bytes[i + 3]) is Some(value) else {
        return None
      }
      out.write_byte(value)
      i = i + 4
    }
  }
  Some(out.to_bytes())
}

///|
fn octal_byte(hi : Byte, mid : Byte, lo : Byte) -> Byte? {
  guard hi >= b'0' &&
    hi <= b'3' &&
    mid >= b'0' &&
    mid <= b'7' &&
    lo >= b'0' &&
    lo <= b'7' else {
    return None
  }
  let n = ((hi - b'0').to_int() << 6) |
    ((mid - b'0').to_int() << 3) |
    (lo - b'0').to_int()
  Some(n.to_byte())
}
