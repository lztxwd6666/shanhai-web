///|
/// A decode of the exact header block hyper-h2's encoder produces for a minimal
/// request. Keeping it here means a change to the decoder is checked against an
/// independent implementation's output, not only against the RFC's examples.
test "decode a block from an independent encoder" {
  let block = b"\x82\x86\x41\x8b\x08\x9d\x5c\x0b\x81\x70\xdc\x08\x99\x69\xbf\x84"
  let decoder = Decoder::new()
  let fields = decoder.decode(block) catch {
    HpackError::BadIndex => fail("bad index")
    HpackError::Truncated => fail("truncated")
    HpackError::BadHuffman => fail("bad huffman")
    HpackError::TooLarge => fail("too large")
    HpackError::BadBlock(m) => fail("bad block: " + m)
  }
  assert_eq(fields.length(), 4)
  assert_eq(fields[0].name, ":method")
  assert_eq(fields[0].value, "GET")
  assert_eq(fields[1].name, ":scheme")
  assert_eq(fields[1].value, "http")
  assert_eq(fields[2].name, ":authority")
  assert_eq(fields[3].name, ":path")
  assert_eq(fields[3].value, "/")
}
