///|
/// The HPACK static table (RFC 7541 Appendix A).
///
/// Index 1 is the first entry; index 0 is invalid. Entries are `(name, value)`
/// with an empty value meaning the entry supplies only a name.
pub let static_table : Array[(String, String)] = [
  (":authority", ""),
  (":method", "GET"),
  (":method", "POST"),
  (":path", "/"),
  (":path", "/index.html"),
  (":scheme", "http"),
  (":scheme", "https"),
  (":status", "200"),
  (":status", "204"),
  (":status", "206"),
  (":status", "304"),
  (":status", "400"),
  (":status", "404"),
  (":status", "500"),
  ("accept-charset", ""),
  ("accept-encoding", "gzip, deflate"),
  ("accept-language", ""),
  ("accept-ranges", ""),
  ("accept", ""),
  ("access-control-allow-origin", ""),
  ("age", ""),
  ("allow", ""),
  ("authorization", ""),
  ("cache-control", ""),
  ("content-disposition", ""),
  ("content-encoding", ""),
  ("content-language", ""),
  ("content-length", ""),
  ("content-location", ""),
  ("content-range", ""),
  ("content-type", ""),
  ("cookie", ""),
  ("date", ""),
  ("etag", ""),
  ("expect", ""),
  ("expires", ""),
  ("from", ""),
  ("host", ""),
  ("if-match", ""),
  ("if-modified-since", ""),
  ("if-none-match", ""),
  ("if-range", ""),
  ("if-unmodified-since", ""),
  ("last-modified", ""),
  ("link", ""),
  ("location", ""),
  ("max-forwards", ""),
  ("proxy-authenticate", ""),
  ("proxy-authorization", ""),
  ("range", ""),
  ("referer", ""),
  ("refresh", ""),
  ("retry-after", ""),
  ("server", ""),
  ("set-cookie", ""),
  ("strict-transport-security", ""),
  ("transfer-encoding", ""),
  ("user-agent", ""),
  ("vary", ""),
  ("via", ""),
  ("www-authenticate", ""),
]

///|
/// The static table entry at a 1-based index, or `None` out of range.
pub fn static_at(index : Int32) -> (String, String)? {
  if index >= 1 && index <= static_table.length() {
    Some(static_table[index - 1])
  } else {
    None
  }
}

///|
/// The first static index that supplies `name`, ignoring the value.
pub fn static_name_index(name : String) -> Int32? {
  let mut i = 0
  while i < static_table.length() {
    let (n, _) = static_table[i]
    if n == name {
      return Some(i + 1)
    }
    i = i + 1
  }
  None
}

///|
/// The exact `(name, value)` static entry index, if the pair is in the table.
pub fn static_pair_index(name : String, value : String) -> Int32? {
  let mut i = 0
  while i < static_table.length() {
    let (n, v) = static_table[i]
    if n == name && v == value {
      return Some(i + 1)
    }
    i = i + 1
  }
  None
}
