///|
/// A byte range from a `Range` header.
#derive(Eq, Debug)
pub struct ByteRange {
  /// Inclusive start offset.
  start : Int64
  /// Exclusive end offset.
  end : Int64
}

///|
/// One parsed range specification, before resolution against a length.
#derive(Eq, Debug)
pub(all) enum Spec {
  /// `first-last`, both inclusive; `last` may exceed the length.
  Closed(Int64, Int64)
  /// `first-`, runs to the end.
  OpenEnded(Int64)
  /// `-suffix`, the last `suffix` bytes.
  Suffix(Int64)
}

///|
/// Parse a `Range` header value for the given representation length.
///
/// Supports only the `bytes` unit, compared case-insensitively (RFC 9110
/// §14.1); anything else yields `None`. Multiple ranges are resolved and returned.
///
/// RFC 9110 §14.2 lets a server ignore or cap a Range. Two caps matter: a
/// request may list at most `max_ranges` ranges (otherwise `0-` repeated N times
/// is N full-file reads), and the resolved ranges together may not cover more
/// than `max_overhead` times the file. Either excess yields `None`, which the
/// `files` and `resource` handlers answer with `416` rather than reading the
/// file.
pub fn parse(
  value : StringView,
  length : Int64,
  max_ranges~ : Int32 = 16,
  max_overhead~ : Int64 = 4L,
) -> Array[ByteRange]? {
  let eq = match value.find("=") {
    Some(i) => i
    None => return None
  }
  let unit = value[:eq].trim()
  if !@http.ascii_eq_ignore_case(unit, "bytes") {
    return None
  }
  let out = []
  let mut total : Int64 = 0
  for part in value[eq + 1:].split(",") {
    if out.length() >= max_ranges {
      return None
    }
    let spec = match parse_spec(part.trim()) {
      Some(s) => s
      None => return None
    }
    let range = match resolve(spec, length) {
      Some(r) => r
      None => return None
    }
    total = total + (range.end - range.start)
    out.push(range)
  }
  if out.length() == 0 {
    None
  } else if total > length * max_overhead {
    // Overlapping or repeated ranges that would read several copies of the
    // file: answer the full representation instead.
    None
  } else {
    Some(out)
  }
}

///|
fn parse_spec(text : StringView) -> Spec? {
  let dash = match text.find("-") {
    Some(i) => i
    None => return None
  }
  let left = text[:dash].trim()
  let right = text[dash + 1:].trim()
  if left.length() == 0 {
    // `-suffix`
    let n = match parse_uint(right) {
      Some(n) => n
      None => return None
    }
    if n == 0 {
      return None
    }
    Some(Suffix(n))
  } else if right.length() == 0 {
    // `first-`
    let n = match parse_uint(left) {
      Some(n) => n
      None => return None
    }
    Some(OpenEnded(n))
  } else {
    let a = match parse_uint(left) {
      Some(n) => n
      None => return None
    }
    let b = match parse_uint(right) {
      Some(n) => n
      None => return None
    }
    if b < a {
      return None
    }
    Some(Closed(a, b))
  }
}

///|
fn resolve(spec : Spec, length : Int64) -> ByteRange? {
  match spec {
    Closed(a, b) =>
      if a >= length {
        None
      } else {
        Some({ start: a, end: min_i64(b + 1, length), })
      }
    OpenEnded(a) =>
      if a >= length {
        None
      } else {
        Some({ start: a, end: length, })
      }
    Suffix(n) =>
      if length == 0 {
        None
      } else {
        Some({ start: max_i64(length - n, 0), end: length, })
      }
  }
}

///|
fn parse_uint(s : StringView) -> Int64? {
  if s.length() == 0 || s.length() > 18 {
    return None
  }
  let mut acc : Int64 = 0
  for c in s {
    match c {
      '0'..<='9' => acc = acc * 10L + (c.to_int() - '0'.to_int()).to_int64()
      _ => return None
    }
  }
  Some(acc)
}

///|
fn min_i64(a : Int64, b : Int64) -> Int64 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn max_i64(a : Int64, b : Int64) -> Int64 {
  if a > b {
    a
  } else {
    b
  }
}

///|
/// The `Content-Range` value for a response satisfying one range.
pub fn content_range(range : ByteRange, length : Int64) -> String {
  "bytes \{range.start}-\{range.end - 1L}/\{length}"
}

///|
test "closed range" {
  let r = parse("bytes=0-99", 1000)
  match r {
    Some(ranges) => assert_eq(ranges, [{ start: 0L, end: 100L, }])
    None => fail("expected ranges")
  }
}

///|
test "open ended and suffix" {
  match parse("bytes=500-", 1000) {
    Some(r) => assert_eq(r, [{ start: 500L, end: 1000L, }])
    None => fail("expected")
  }
  match parse("bytes=-100", 1000) {
    Some(r) => assert_eq(r, [{ start: 900L, end: 1000L, }])
    None => fail("expected")
  }
}

///|
test "clamp at end" {
  match parse("bytes=900-5000", 1000) {
    Some(r) => assert_eq(r, [{ start: 900L, end: 1000L, }])
    None => fail("expected")
  }
}

///|
test "multiple ranges" {
  match parse("bytes=0-9,20-29", 100) {
    Some(r) =>
      assert_eq(r, [{ start: 0L, end: 10L, }, { start: 20L, end: 30L, }])
    None => fail("expected")
  }
}

///|
test "invalid ranges" {
  assert_eq(parse("items=0-9", 100), None)
  assert_eq(parse("bytes=10-5", 100), None)
  assert_eq(parse("bytes=-0", 100), None)
  assert_eq(parse("bytes=100-200", 100), None)
  assert_eq(parse("bytes=", 100), None)
}

///|
test "content range text" {
  match parse("bytes=0-99", 1000) {
    Some(r) => assert_eq(content_range(r[0], 1000), "bytes 0-99/1000")
    None => fail("expected")
  }
}

///|
/// An abusive range list is ignored rather than amplified.
test "range count and total are capped" {
  // Way more ranges than the cap, each asking for the whole file.
  let b = @buffer.Buffer()
  b.write_string_utf8("bytes=")
  for i in 0..<100 {
    if i > 0 {
      b.write_byte(b',')
    }
    b.write_string_utf8("0-999999")
  }
  assert_eq(parse(b.to_bytes().to_unchecked_string(), 1000000L), None)
}
