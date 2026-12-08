///|
/// Range-request limits. RFC 9110 §14.2 permits a server to ignore or cap the
/// Range header; without a cap, many overlapping full-file ranges turn one
/// request into N full-file reads.

///|
test "a huge number of ranges is refused" {
  // 200 copies of `0-` would each read the whole file.
  let text = "bytes=" + Array::make(200, "0-").join(",")
  assert_eq(parse(text, 1000), None)
}

///|
test "ranges whose total exceeds the file are refused" {
  // 16 overlapping full-file ranges: each is valid alone, together they ask to
  // read 16x the file.
  let text = "bytes=" + Array::make(16, "0-").join(",")
  assert_eq(parse(text, 1000), None)
}

///|
test "a small number of disjoint ranges is accepted" {
  match parse("bytes=0-9,20-29,40-49", 100) {
    Some(r) => assert_eq(r.length(), 3)
    None => fail("expected ranges")
  }
}

///|
test "a handful of overlapping ranges within the file is accepted" {
  // Two ranges are harmless even if they overlap.
  match parse("bytes=0-50,25-75", 100) {
    Some(r) => assert_eq(r.length(), 2)
    None => fail("expected ranges")
  }
}
