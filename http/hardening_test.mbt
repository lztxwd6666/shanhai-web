///|
/// Rejections that prevent mis-framing rather than merely mis-parsing.
test "a chunk larger than Int32 is rejected, not truncated" {
  // 0x1_0000_0000 truncates to 0, which would read as the terminator.
  let raw = b"100000000\r\nx\r\n0\r\n\r\n"
  let r = try {
    ignore(decode_chunked(raw, max_body=1024))
    false
  } catch {
    BodyError::BadChunkSize(_) => true
    BodyError::TooLarge(..) => true
    _ => false
  }
  assert_true(r)
}

///|
test "a normal chunk still decodes" {
  match decode_chunked(b"3\r\nabc\r\n0\r\n\r\n", max_body=1024) {
    Chunked::Done(b, _) => assert_eq(b, b"abc")
    Chunked::Incomplete(_, _) => fail("expected a frame")
  }
}
