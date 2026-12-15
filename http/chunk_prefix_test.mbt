///|
/// A streaming reader can enter the data state before a whole chunk arrives.
test "chunk prefix consumes just the header, not chunk data" {
  let header = b"12;id=1\r\n"
  for n in 0..<header.length() {
    assert_eq(parse_chunk_prefix(header[:n]), None)
  }
  assert_eq(parse_chunk_prefix(header + b"abc"), Some((18, header.length())))
}

///|
/// A zero chunk alone is not EOF: wait for the trailer section to terminate.
test "zero chunk prefix includes trailers and stops at the empty line" {
  let last = b"0\r\nX-Sum: 9\r\n\r\n"
  for n in 0..<last.length() {
    assert_eq(parse_chunk_prefix(last[:n]), None)
  }
  assert_eq(parse_chunk_prefix(last + b"next"), Some((0, last.length())))
}

///|
test "a CR split at the metadata byte limit does not reject a complete line" {
  let line = @utf8.encode("1;" + "e".repeat(8190) + "\r")
  assert_eq(parse_chunk_prefix(line), None)
  assert_eq(parse_chunk_prefix(line + b"\n"), Some((1, 8194)))
  let trailer = @utf8.encode("0\r\nX: " + "t".repeat(8187) + "\r\n\r")
  assert_eq(parse_chunk_prefix(trailer), None)
  assert_eq(
    parse_chunk_prefix(trailer + b"\n"),
    Some((0, trailer.length() + 1)),
  )
}
