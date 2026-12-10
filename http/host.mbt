///|
/// Host identity: the name a request is addressed to, reduced to one spelling.
///
/// The same host reaches the server in many shapes: `Example.COM`,
/// `example.com:8443`, `example.com.`. Every subsystem that has to answer
/// "which host is this?" — guards, TLS certificate selection, logging — needs
/// the same answer, so the reduction lives here instead of in each of them.
///
/// The rules (RFC 3986 §3.2.2 for the syntax, RFC 9110 §7.2 for the field):
///
/// - an empty value, whitespace, a control character, a userinfo `@`, or a `/`
///   is not a host;
/// - a value that starts with `[` is an IPv6 literal: it needs a matching `]`,
///   the brackets are kept, and only a decimal port may follow;
/// - otherwise there is at most one `:`, and what follows it is a decimal
///   port;
/// - at most one trailing dot is removed;
/// - ASCII letters fold to lower case.
///
/// The port only decides whether the value is well formed; it is not part of
/// the identity. IPv6 literals are compared as written: `[::1]` and
/// `[0:0:0:0:0:0:0:1]` are two identities.
pub fn normalize_host(authority : StringView) -> String? {
  let bytes = @utf8.encode(authority)
  let n = bytes.length()
  if n == 0 {
    return None
  }
  for i in 0..<n {
    let byte = bytes[i]
    // A Host field is one authority: whitespace, a control character, a
    // userinfo marker, or a path separator means the value is not one.
    if byte <= 0x20 || byte == 0x7F || byte == b'@' || byte == b'/' {
      return None
    }
  }
  if bytes[0] == b'[' {
    return normalize_bracketed(bytes, n)
  }
  // `host` or `host:port`: a second colon means the value is neither.
  let mut colon = -1
  for i in 0..<n {
    if bytes[i] == b':' {
      if colon >= 0 {
        return None
      }
      colon = i
    }
  }
  if colon < 0 {
    return normalize_name(bytes, 0, n)
  }
  // The port is checked, not parsed: a value that does not fit an integer is
  // still a syntactically valid port, and parsing it would need a branch this
  // function does not need.
  if !is_decimal(bytes, colon + 1, n) {
    return None
  }
  normalize_name(bytes, 0, colon)
}

///|
/// Whether every byte in `[start, end)` is a decimal digit.
///
/// An empty range is not a number: `host:` has no port at all.
fn is_decimal(bytes : Bytes, start : Int32, end : Int32) -> Bool {
  if start >= end {
    return false
  }
  for i in start..<end {
    let byte = bytes[i]
    if byte < b'0' || byte > b'9' {
      return false
    }
  }
  true
}

///|
/// The host name in `[start, end)`, with one trailing dot removed and ASCII
/// letters folded to lower case.
fn normalize_name(bytes : Bytes, start : Int32, end : Int32) -> String? {
  let mut last = end
  if last > start && bytes[last - 1] == b'.' {
    last = last - 1
  }
  if last <= start {
    return None
  }
  // One dot is the root label; a second one (`example.com..`) is a malformed
  // name, not a name with a root label.
  if bytes[last - 1] == b'.' {
    return None
  }
  let out = @buffer.Buffer()
  for i in start..<last {
    out.write_byte(fold_lower(bytes[i]))
  }
  Some(@utf8.decode_lossy(out.to_bytes()))
}

///|
/// The host name in `[start, end)`, keeping the brackets of an IPv6 literal.
fn normalize_bracketed(bytes : Bytes, n : Int32) -> String? {
  let mut close = -1
  for i in 1..<n {
    if bytes[i] == b']' {
      close = i
      break
    }
  }
  if close < 0 {
    return None
  }
  if close == 1 {
    return None
  }
  // The literal is hex digits and colons, and it has to name something.
  let mut has_digit = false
  for i in 1..<close {
    let byte = bytes[i]
    if byte == b':' {
      continue
    }
    if !is_hex(byte) {
      return None
    }
    has_digit = true
  }
  if !has_digit {
    return None
  }
  // After the bracket: nothing, or a decimal port.
  if close + 1 < n {
    if bytes[close + 1] != b':' {
      return None
    }
    if !is_decimal(bytes, close + 2, n) {
      return None
    }
  }
  let out = @buffer.Buffer()
  out.write_byte(b'[')
  for i in 1..<close {
    let byte = bytes[i]
    // Only the hex letters fold; the digits and the colons stay as they are.
    if byte >= b'A' && byte <= b'F' {
      out.write_byte((byte.to_int() + 32).to_byte())
    } else {
      out.write_byte(byte)
    }
  }
  out.write_byte(b']')
  Some(@utf8.decode_lossy(out.to_bytes()))
}

///|
fn is_hex(byte : Byte) -> Bool {
  (byte >= b'0' && byte <= b'9') ||
  (byte >= b'a' && byte <= b'f') ||
  (byte >= b'A' && byte <= b'F')
}

///|
fn fold_lower(byte : Byte) -> Byte {
  if byte >= b'A' && byte <= b'Z' {
    (byte.to_int() + 32).to_byte()
  } else {
    byte
  }
}
