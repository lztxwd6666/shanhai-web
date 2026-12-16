///|
/// A percent-decoding error.
#derive(Debug, Eq)
pub suberror UriError {
  /// A `%` escape was not followed by two hex digits.
  BadEscape(String)
  /// The decoded bytes were not valid UTF-8.
  BadUtf8
}

///|
/// Decode `%XX` escapes in a path component.
///
/// `+` is left alone: it means space only in form bodies (application/x-www-form-urlencoded),
/// not in paths or path-segment parameters.
pub fn percent_decode(input : StringView) -> String raise UriError {
  decode_component(input, plus_as_space=false)
}

///|
fn decode_component(
  input : StringView,
  plus_as_space~ : Bool,
) -> String raise UriError {
  let out = @buffer.Buffer()
  let bytes = @utf8.encode(input)
  let mut i = 0
  while i < bytes.length() {
    let b = bytes[i]
    if b == b'%' {
      if i + 2 >= bytes.length() {
        raise bad_escape(input, plus_as_space)
      }
      let hi = hex_digit(bytes[i + 1])
      let lo = hex_digit(bytes[i + 2])
      match (hi, lo) {
        (Some(hi), Some(lo)) => out.write_byte((hi * 16 + lo).to_byte())
        _ => raise bad_escape(input, plus_as_space)
      }
      i = i + 3
    } else {
      out.write_byte(if plus_as_space && b == b'+' { b' ' } else { b })
      i = i + 1
    }
  }
  @utf8.decode(out.to_bytes()) catch {
    _ => raise BadUtf8
  }
}

///|
/// Decode a form-encoded component: `+` becomes space and `%XX` decodes.
pub fn form_decode(input : StringView) -> String raise UriError {
  decode_component(input, plus_as_space=true)
}

///|
/// Preserve the original diagnostic's normalized form input on error.
fn bad_escape(input : StringView, plus_as_space : Bool) -> UriError {
  BadEscape(if plus_as_space { plus_to_space(input) } else { input.to_owned() })
}

///|
fn plus_to_space(input : StringView) -> String {
  let out = @buffer.Buffer()
  for b in @utf8.encode(input) {
    if b == b'+' {
      out.write_byte(b' ')
    } else {
      out.write_byte(b)
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Percent-encode a string for use in a path segment.
/// Unreserved characters (ALPHA / DIGIT / `-._~`) and `/` are left as-is.
pub fn percent_encode_path(input : StringView) -> String {
  encode_with(input, fn(b) { is_unreserved(b) || b == b'/' })
}

///|
/// Percent-encode a string for use in a query key or value (RFC 3986 §3.4).
/// Space becomes `%20`; `+` is not produced.
pub fn percent_encode_query(input : StringView) -> String {
  encode_with(input, fn(b) { is_unreserved(b) })
}

///|
fn encode_with(input : StringView, keep : (Byte) -> Bool) -> String {
  let out = @buffer.Buffer()
  for b in @utf8.encode(input) {
    if keep(b) {
      out.write_byte(b)
    } else {
      out.write_byte(b'%')
      out.write_byte(hex_char(b / 16))
      out.write_byte(hex_char(b % 16))
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn hex_char(n : Byte) -> Byte {
  match n {
    n if n < 10 => b'0' + n
    _ => b'A' + (n - 10)
  }
}

///|
fn hex_digit(b : Byte) -> Int32? {
  match b {
    b'0'..<=b'9' => Some((b - b'0').to_int())
    b'a'..<=b'f' => Some((b - b'a').to_int() + 10)
    b'A'..<=b'F' => Some((b - b'A').to_int() + 10)
    _ => None
  }
}

///|
fn is_unreserved(b : Byte) -> Bool {
  match b {
    b'A'..<=b'Z' | b'a'..<=b'z' | b'0'..<=b'9' | b'-' | b'.' | b'_' | b'~' =>
      true
    _ => false
  }
}

///|
/// A parsed query string: ordered key/value pairs with percent-decoding applied.
pub struct Query {
  pairs : Array[(String, String)]
}

///|
/// Build a query from decoded key/value pairs, keeping duplicates in order.
/// Copies the array so a caller can reuse it. Serialization encodes the pairs.
pub fn Query::from_pairs(pairs : Array[(String, String)]) -> Query {
  { pairs: pairs.copy(), }
}

///|
pub fn Query::parse(raw : StringView) -> Query raise UriError {
  let pairs = []
  for part in raw.split("&") {
    if part.length() == 0 {
      continue
    }
    let (key, value) = match part.find("=") {
      Some(i) => (part[:i], part[i + 1:])
      None => (part, "")
    }
    pairs.push((form_decode(key), form_decode(value)))
  }
  { pairs, }
}

///|
pub fn Query::get(self : Query, key : StringView) -> String? {
  for pair in self.pairs {
    let (k, v) = pair
    if k == key.to_owned() {
      return Some(v)
    }
  }
  None
}

///|
pub fn Query::get_all(self : Query, key : StringView) -> Array[String] {
  let out = []
  for pair in self.pairs {
    let (k, v) = pair
    if k == key.to_owned() {
      out.push(v)
    }
  }
  out
}

///|
pub fn Query::pairs(self : Query) -> Array[(String, String)] {
  self.pairs
}

///|
pub fn Query::to_string(self : Query) -> String {
  let parts = []
  for pair in self.pairs {
    let (k, v) = pair
    parts.push(percent_encode_query(k) + "=" + percent_encode_query(v))
  }
  parts.join("&")
}

///|
test "percent decode" {
  assert_eq(percent_decode("/a%20b"), "/a b")
  assert_eq(percent_decode("%2F"), "/")
  assert_eq(percent_decode("100%25"), "100%")
}

///|
test "percent decode escapes" {
  let r = Ok(percent_decode("%zz")) catch {
    UriError::BadEscape(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "form decode" {
  assert_eq(form_decode("a+b"), "a b")
  assert_eq(form_decode("a%20b"), "a b")
}

///|
test "percent encode" {
  assert_eq(percent_encode_path("/a b"), "/a%20b")
  assert_eq(percent_encode_query("a b&c=d"), "a%20b%26c%3Dd")
}

///|
test "query parse" {
  let q = Query::parse("a=1&b=hello+world&a=2")
  assert_eq(q.get("a"), Some("1"))
  assert_eq(q.get_all("a"), ["1", "2"])
  assert_eq(q.get("b"), Some("hello world"))
  assert_eq(q.get("missing"), None)
}

///|
test "query roundtrip" {
  let q = Query::parse("x=1&y=a%20b")
  assert_eq(q.to_string(), "x=1&y=a%20b")
}
