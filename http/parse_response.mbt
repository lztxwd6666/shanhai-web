///|
/// An HTTP/1.x response's version, numeric status and header fields.
/// A reason phrase is not retained; the status code is authoritative.
pub struct ResponseHead {
  version : Version
  status : Int32
  headers : Headers
}

///|
/// The result of reading the head of one response from a byte prefix.
pub(all) enum ParsedResponseHead {
  /// Fields and bytes consumed, including the final empty line.
  Complete(ResponseHead, Int32)
  /// The caller must supply more bytes to finish the response head.
  Incomplete
}

///|
/// Parse one HTTP/1.x response head, examining at most `limits.head` bytes.
/// The remainder is not consumed. The caller still decides whether a body is
/// permitted and how it is framed, including after HEAD and informational
/// responses.
pub fn parse_response_head(
  buf : BytesView,
  limits~ : Limits = default_limits,
) -> ParsedResponseHead raise ParseError {
  let budget = limits.head.max(0)
  let prefix = buf[:buf.length().min(budget)]
  guard find_head_end(prefix) is Some(consumed) else {
    guard buf.length() < budget else {
      raise TooLarge("response head exceeds {budget} bytes")
    }
    return Incomplete
  }
  let (status_line, fields) = split_line(prefix[:consumed])
  let (version, status) = parse_response_status_line(status_line)
  let headers = parse_fields(fields, limits~)
  Complete({ version, status, headers, }, consumed)
}

///|
fn parse_response_status_line(
  line : BytesView,
) -> (Version, Int32) raise ParseError {
  // Eight version bytes, a space, and exactly three status digits.
  guard line.length() >= 12 && line[8] == b' ' else {
    raise Malformed("bad response status line")
  }
  guard Version::parse_bytes(line[:8]) is Some(version) else {
    raise UnsupportedVersion("expected HTTP/1.0 or HTTP/1.1 response")
  }
  let mut status = 0
  for digit in line[9:12] {
    guard digit >= b'0' && digit <= b'9' else {
      raise Malformed("bad response status code")
    }
    status = status * 10 + digit.to_int() - b'0'.to_int()
  }
  guard status >= 100 && status <= 599 else {
    raise Malformed("response status code out of range")
  }
  if line.length() > 12 {
    guard line[12] == b' ' else { raise Malformed("bad response status line") }
    // Permit status lines without a reason phrase and ignore valid phrases.
    for byte in line[13:] {
      guard byte == b'\t' || (byte >= b' ' && byte != 0x7F) else {
        raise Malformed("invalid response reason phrase")
      }
    }
  }
  (version, status)
}
