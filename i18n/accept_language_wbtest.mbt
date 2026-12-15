///|
/// White-box tests for the `Accept-Language` parser: qvalue grammar, truncated
/// input, and the stable ordering that keeps equal weights in field order.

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
  assert_eq(parse_qvalue("2"), None)
  assert_eq(parse_qvalue("1.5"), None)
  assert_eq(parse_qvalue("0.1234"), None)
  assert_eq(parse_qvalue("1.001"), None)
  assert_eq(parse_qvalue("q=0.5"), None)
  assert_eq(parse_qvalue("0x"), None)
  assert_eq(parse_qvalue("0.x"), None)
  assert_eq(parse_qvalue(""), None)
}

///|
test "every prefix of a valid header parses" {
  let header = "zh-Hant;q=0.9, en;q=0.8, fr-CA;q=0.5, *;q=0.1"
  for i in 0..<=header.length() {
    // A truncated header must never raise; dropping the incomplete tail is
    // the whole failure model.
    let _ = parse_ranges(header[:i])
  }
}

///|
test "a malformed weight drops only its range" {
  let ranges = parse_ranges("en;q=bogus, de")
  assert_eq(ranges.length(), 1)
  assert_eq(ranges[0].tag, Some("de"))
  assert_eq(ranges[0].quality, 1000)
}

///|
test "unknown parameters do not hide a valid weight" {
  let ranges = parse_ranges("en;level=1;q=0.1, de;q=0.9")
  assert_eq(ranges[0].tag, Some("de"))
  assert_eq(ranges[0].quality, 900)
  assert_eq(ranges[1].tag, Some("en"))
  assert_eq(ranges[1].quality, 100)
}

///|
test "equal weights keep header order" {
  let plain = parse_ranges("en, fr, de")
  let weighted = parse_ranges("en;q=0.5, fr;q=0.5, de;q=0.5")
  assert_eq(plain[0].tag, Some("en"))
  assert_eq(plain[1].tag, Some("fr"))
  assert_eq(plain[2].tag, Some("de"))
  assert_eq(weighted[0].tag, Some("en"))
  assert_eq(weighted[1].tag, Some("fr"))
  assert_eq(weighted[2].tag, Some("de"))
}

///|
test "truncation chain is most specific first" {
  assert_eq(truncations("zh-hant-tw"), ["zh-hant-tw", "zh-hant", "zh"])
  assert_eq(truncations("en"), ["en"])
}

///|
test "the last q parameter wins" {
  let ranges = parse_ranges("en;q=0.1;q=0.9, de;q=0.5")
  assert_eq(ranges[0].tag, Some("en"))
  assert_eq(ranges[0].quality, 900)
}

///|
test "the q parameter name is case-insensitive" {
  let upper = parse_ranges("en;Q=0.9, de;q=0.5")
  assert_eq(upper[0].tag, Some("en"))
  let mixed = parse_ranges("en;q=0.9;Q=0.1, de;q=0.5")
  assert_eq(mixed[0].tag, Some("de"))
}
