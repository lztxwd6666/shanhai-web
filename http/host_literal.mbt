///|
/// RFC 3986 §3.2.2: one "::" can stand for one or more 16-bit groups.
/// An embedded dotted decimal address occupies the final two groups.
fn valid_ip_literal(value : BytesView) -> Bool {
  let n = value.length()
  guard n > 0 else { return false }
  if value[0] == b'v' || value[0] == b'V' {
    return valid_ip_future(value)
  }
  let mut compressed = value.has_prefix(b"::")
  let mut pos = if compressed { 2 } else { 0 }
  let mut groups = 0
  while pos < n {
    let start = pos
    while pos < n && is_hex(value[pos]) {
      pos = pos + 1
    }
    if pos < n && value[pos] == b'.' {
      guard valid_ipv4_tail(value[start:]) else { return false }
      groups = groups + 2
      break
    }
    guard pos > start && pos - start <= 4 else { return false }
    groups = groups + 1
    if pos == n {
      break
    }
    guard value[pos] == b':' && pos + 1 < n else { return false }
    pos = pos + 1
    if value[pos] == b':' {
      guard !compressed else { return false }
      compressed = true
      pos = pos + 1
    }
  }
  if compressed {
    groups < 8
  } else {
    groups == 8
  }
}

///|
fn valid_ipv4_tail(value : BytesView) -> Bool {
  let mut pos = 0
  for i in 0..<4 {
    if i > 0 {
      guard pos < value.length() && value[pos] == b'.' else { return false }
      pos = pos + 1
    }
    let start = pos
    let mut octet = 0
    while pos < value.length() && value[pos] >= b'0' && value[pos] <= b'9' {
      octet = octet * 10 + (value[pos] - b'0').to_int()
      guard octet <= 255 else { return false }
      pos = pos + 1
    }
    guard pos > start && (pos == start + 1 || value[start] != b'0') else {
      return false
    }
  }
  pos == value.length()
}

///|
/// IPvFuture is syntactically a host literal. Matching it as a string
/// does not require network support for that address family.
fn valid_ip_future(value : BytesView) -> Bool {
  let mut pos = 1
  while pos < value.length() && is_hex(value[pos]) {
    pos = pos + 1
  }
  guard pos > 1 && pos + 1 < value.length() && value[pos] == b'.' else {
    return false
  }
  for byte in value[pos + 1:] {
    guard byte == b':' || is_name_byte(byte) else { return false }
  }
  true
}

///|
/// Unreserved characters and sub-delimiters shared by reg-name and IPvFuture.
fn is_name_byte(b : Byte) -> Bool {
  if is_unreserved(b) {
    return true
  }
  match b {
    b'!'
    | b'$'
    | b'&'
    | b'\''
    | b'('
    | b')'
    | b'*'
    | b'+'
    | b','
    | b';'
    | b'=' => true
    _ => false
  }
}
