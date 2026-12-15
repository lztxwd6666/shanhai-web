///|
/// Parse one RFC 9110 qvalue into thousandths.
///
/// The grammar is `( "0" [ "." 0*3DIGIT ] ) / ( "1" [ "." 0*3("0") ] )`, so
/// `0.`, `0.5`, `0.500`, `1`, and `1.000` parse, while `2`, `1.5`, `0.1234`,
/// `1.001`, the empty string, and a parameter name included in the value do
/// not.
pub fn parse_qvalue(value : StringView) -> Int32? {
  let len = value.length()
  if len == 0 {
    return None
  }
  let first = value.code_unit_at(0)
  if first != 48 && first != 49 {
    return None
  }
  let is_one = first == 49
  if len == 1 {
    return Some(if is_one { 1000 } else { 0 })
  }
  if value.code_unit_at(1) != 46 {
    return None
  }
  let frac = len - 2
  if frac > 3 {
    return None
  }
  let mut acc : Int32 = 0
  for i in 2..<len {
    let c = value.code_unit_at(i)
    if c < 48 || c > 57 {
      return None
    }
    // `1` only accepts zeroes after the dot.
    if is_one && c != 48 {
      return None
    }
    acc = acc * 10 + (c - 48).to_int()
  }
  if is_one {
    Some(1000)
  } else {
    // Scale the fraction to thousandths: "0.5" -> 500, "0.500" -> 500.
    let mut scaled = acc
    for _ in 0..<(3 - frac) {
      scaled = scaled * 10
    }
    Some(scaled)
  }
}

///|
test "parse_qvalue follows RFC 9110" {
  assert_eq(parse_qvalue("0"), Some(0))
  assert_eq(parse_qvalue("0."), Some(0))
  assert_eq(parse_qvalue("0.5"), Some(500))
  assert_eq(parse_qvalue("0.50"), Some(500))
  assert_eq(parse_qvalue("0.500"), Some(500))
  assert_eq(parse_qvalue("0.000"), Some(0))
  assert_eq(parse_qvalue("1"), Some(1000))
  assert_eq(parse_qvalue("1."), Some(1000))
  assert_eq(parse_qvalue("1.0"), Some(1000))
  assert_eq(parse_qvalue("1.000"), Some(1000))
  assert_eq(parse_qvalue("0x"), None)
  assert_eq(parse_qvalue("0.x"), None)
  assert_eq(parse_qvalue("2"), None)
  assert_eq(parse_qvalue("1.5"), None)
  assert_eq(parse_qvalue("0.1234"), None)
  assert_eq(parse_qvalue("1.001"), None)
  assert_eq(parse_qvalue("q=0.5"), None)
  assert_eq(parse_qvalue(""), None)
}
