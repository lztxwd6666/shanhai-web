///|
/// HPACK test vectors from RFC 7541 Appendix C, plus round trips.
///
/// The RFC vectors are the only way to know the Huffman and integer codecs
/// agree with other implementations; a round trip alone would pass even if both
/// sides were wrong in the same way.

///|
fn hex(bytes : BytesView) -> String {
  let out = @buffer.Buffer()
  for b in bytes {
    let v = b.to_int()
    out.write_byte(hex_digit_byte(v >> 4))
    out.write_byte(hex_digit_byte(v & 0xF))
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn hex_digit_byte(v : Int32) -> Byte {
  if v < 10 {
    ('0'.to_int() + v).to_byte()
  } else {
    ('a'.to_int() + v - 10).to_byte()
  }
}

///|
fn unhex(text : StringView) -> Bytes {
  let out = @buffer.Buffer()
  let bytes = @utf8.encode(text.to_owned())
  let mut i = 0
  while i + 1 < bytes.length() {
    let high = hex_value(bytes[i].to_int())
    let low = hex_value(bytes[i + 1].to_int())
    out.write_byte(((high << 4) | low).to_byte())
    i = i + 2
  }
  out.to_bytes()
}

///|
fn hex_value(v : Int32) -> Int32 {
  if v >= '0'.to_int() && v <= '9'.to_int() {
    v - '0'.to_int()
  } else if v >= 'a'.to_int() && v <= 'f'.to_int() {
    v - 'a'.to_int() + 10
  } else if v >= 'A'.to_int() && v <= 'F'.to_int() {
    v - 'A'.to_int() + 10
  } else {
    0
  }
}

///|
test "huffman rfc 7541 c.4.1 www.example.com" {
  let decoded = huffman_decode(unhex("f1e3c2e5f23a6ba0ab90f4ff")) catch {
    _ => fail("decode")
  }
  assert_eq(@utf8.decode_lossy(decoded), "www.example.com")
}

///|
test "huffman rfc 7541 c.4.2 no-cache" {
  let decoded = huffman_decode(unhex("a8eb10649cbf")) catch {
    _ => fail("decode")
  }
  assert_eq(@utf8.decode_lossy(decoded), "no-cache")
}

///|
test "huffman rfc 7541 c.4.3 custom-key custom-value" {
  let decoded = huffman_decode(unhex("25a849e95ba97d7f")) catch {
    _ => fail("decode")
  }
  assert_eq(@utf8.decode_lossy(decoded), "custom-key")
  let decoded2 = huffman_decode(unhex("25a849e95bb8e8b4bf")) catch {
    _ => fail("decode")
  }
  assert_eq(@utf8.decode_lossy(decoded2), "custom-value")
}

///|
test "huffman re-encodes to the rfc bytes" {
  assert_eq(hex(huffman_encode(b"www.example.com")), "f1e3c2e5f23a6ba0ab90f4ff")
  assert_eq(hex(huffman_encode(b"no-cache")), "a8eb10649cbf")
}

///|
test "huffman standard padding is not an error" {
  // `www.example.com` ends on a byte boundary after padding, so the valid
  // encoding decodes; this pins that no trailing-bits check rejects it.
  let decoded = huffman_decode(unhex("f1e3c2e5f23a6ba0ab90f4ff")) catch {
    _ => fail("decode")
  }
  assert_eq(@utf8.decode_lossy(decoded), "www.example.com")
}

///|
test "huffman rejects EOS" {
  let r = try {
    ignore(huffman_decode(unhex("ffffffff")))
    false
  } catch {
    HuffmanError::UnexpectedEos => true
    _ => false
  }
  assert_true(r)
}

///|
test "huffman rejects bad padding" {
  // The RFC 7541 C.4.1 string truncated mid-code must not decode.
  let r = try {
    ignore(huffman_decode(unhex("f1e3c2e5f23a6ba0ab90f4")))
    false
  } catch {
    _ => true
  }
  assert_true(r)
}

///|
test "huffman round trip over all single bytes" {
  for i in 0..<256 {
    let one = Bytes::from_array([i.to_byte()])
    let encoded = huffman_encode(one)
    let decoded = huffman_decode(encoded) catch { _ => fail("round trip") }
    assert_eq(decoded, one)
  }
}

///|
test "huffman round trip over a long ascii string" {
  let text = "the quick brown fox jumps over the lazy dog /users/42?page=2"
  let encoded = huffman_encode(@utf8.encode(text))
  let decoded = huffman_decode(encoded) catch { _ => fail("round trip") }
  assert_eq(@utf8.decode_lossy(decoded), text)
}

///|
test "huffman encodes nothing as nothing" {
  assert_eq(huffman_encode(b""), b"")
  assert_eq(huffman_decode(b"") catch { _ => fail("empty") }, b"")
}
