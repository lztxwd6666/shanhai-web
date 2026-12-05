///|
/// ASCII case folding helpers used across header and token handling.
///
/// Only ASCII is folded: HTTP tokens are ASCII by definition, and folding
/// non-ASCII would require Unicode case tables this framework deliberately
/// does not carry into its hot path.

///|
/// Whether two ASCII strings are equal ignoring case.
pub fn eq_ignore_case(a : StringView, b : StringView) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if lower(a.code_unit_at(i)) != lower(b.code_unit_at(i)) {
      return false
    }
  }
  true
}

///|
/// Lower-case one ASCII code unit; non-ASCII is returned unchanged.
pub fn lower(c : UInt16) -> UInt16 {
  if c >= 65 && c <= 90 {
    c + 32
  } else {
    c
  }
}

///|
/// Lower-case an ASCII string.
pub fn to_lower(s : StringView) -> String {
  let out = @buffer.Buffer()
  for b in @utf8.encode(s) {
    if b >= b'A' && b <= b'Z' {
      out.write_byte(b + 32)
    } else {
      out.write_byte(b)
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
test "eq ignore case" {
  assert_true(eq_ignore_case("Content-Type", "content-type"))
  assert_false(eq_ignore_case("a", "ab"))
  assert_false(eq_ignore_case("é", "É"))
}

///|
test "lower" {
  assert_eq(to_lower("Content-TYPE"), "content-type")
  assert_eq(to_lower("abc123"), "abc123")
}
