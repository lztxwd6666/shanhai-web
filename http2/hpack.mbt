///|
/// HPACK integer and string primitives (RFC 7541 §5).
///
/// Both use the same prefix-integer encoding: an N-bit prefix holds values up
/// to `2^N - 1`; larger values continue in 7-bit groups with a continuation bit.
pub(all) suberror HpackError {
  /// The byte stream ended in the middle of an integer or string.
  Truncated
  /// A length or index was larger than the implementation allows.
  TooLarge
  /// The dynamic table index is out of range.
  BadIndex
  /// A string used a Huffman encoding that does not decode.
  BadHuffman
  /// A header block violated a structural rule (e.g. size update not first).
  BadBlock(String)
}

///|
/// The result of decoding one value from a byte prefix, and how many bytes it
/// consumed.
pub(all) struct Consumed[T](T, Int32)

///|
/// Decode an N-bit prefix integer.
///
/// `prefix_bits` is 1..8 and the first byte's high bits are already known to
/// belong to the caller's pattern; the low `prefix_bits` are the integer's
/// first part.
pub fn decode_int(
  data : BytesView,
  prefix_bits : Int32,
) -> Consumed[Int32] raise HpackError {
  guard data.length() > 0 else { raise Truncated }
  let mask = (1 << prefix_bits) - 1
  let first = data[0].to_int() & mask
  if first < mask {
    return Consumed(first, 1)
  }
  let mut value = mask
  let mut shift = 0
  let mut pos = 1
  for ;; {
    guard pos < data.length() else { raise Truncated }
    let byte = data[pos].to_int()
    // Reject an integer that would not fit an Int32; a peer that sends one is
    // malformed, and letting it overflow would make the index negative.
    if shift > 21 {
      raise TooLarge
    }
    value = value + ((byte & 0x7F) << shift)
    pos = pos + 1
    if (byte & 0x80) == 0 {
      return Consumed(value, pos)
    }
    shift = shift + 7
  }
}

///|
/// Encode an integer with an N-bit prefix into a buffer. The caller has already
/// written the pattern bits; this ORs in the prefix's low bits only when the
/// value fits, otherwise writes the max prefix and the continuation groups.
pub fn encode_int(
  out : @buffer.Buffer,
  value : Int32,
  prefix_bits : Int32,
  pattern : Int32,
) -> Unit {
  let mask = (1 << prefix_bits) - 1
  if value < mask {
    out.write_byte((pattern | value).to_byte())
    return
  }
  out.write_byte((pattern | mask).to_byte())
  let mut rest = value - mask
  while rest >= 128 {
    out.write_byte(((rest & 0x7F) | 0x80).to_byte())
    rest = rest >> 7
  }
  out.write_byte(rest.to_byte())
}

///|
/// Whether a string should be Huffman-encoded, per the RFC's preference for the
/// shorter form.
pub fn should_huffman(value : BytesView) -> Bool {
  huffman_encoded_len(value) < value.length().to_int()
}

///|
/// Decode a string literal: an H bit, a 7-bit length, then the bytes.
pub fn decode_string(data : BytesView) -> Consumed[Bytes] raise HpackError {
  guard data.length() > 0 else { raise Truncated }
  let huffman = (data[0].to_int() & 0x80) != 0
  let len = decode_int(data, 7) catch { _ => raise Truncated }
  let (length, header_len) = (len.0, len.1)
  guard length >= 0 && header_len + length <= data.length() else {
    raise Truncated
  }
  let raw = data[header_len:header_len + length].to_owned()
  let bytes = if huffman {
    huffman_decode(raw) catch {
      _ => raise BadHuffman
    }
  } else {
    raw
  }
  Consumed(bytes, header_len + length)
}

///|
/// Encode a string literal, using Huffman when it is shorter.
pub fn encode_string(out : @buffer.Buffer, value : BytesView) -> Unit {
  if should_huffman(value) {
    let encoded = huffman_encode(value)
    encode_int(out, encoded.length(), 7, 0x80)
    out.write_bytesview(encoded)
  } else {
    encode_int(out, value.length(), 7, 0)
    out.write_bytesview(value)
  }
}

///|
test "integer prefix decoding" {
  // RFC 7541 C.1: 10 with a 5-bit prefix is one byte 0x0a.
  let r = decode_int(b"\x0a", 5) catch { _ => fail("int") }
  assert_eq(r.0, 10)
  assert_eq(r.1, 1)
  // C.1.2: 1337 with a 5-bit prefix is 31, 154, 10.
  let r2 = decode_int(b"\x1f\x9a\x0a", 5) catch { _ => fail("int2") }
  assert_eq(r2.0, 1337)
  assert_eq(r2.1, 3)
  // C.1.3: 42 with an 8-bit prefix is one byte.
  let r3 = decode_int(b"\x2a", 8) catch { _ => fail("int3") }
  assert_eq(r3.0, 42)
  assert_eq(r3.1, 1)
}

///|
test "integer encode round trips" {
  for value in [0, 1, 30, 31, 127, 128, 1337, 65535, 1_000_000] {
    let out = @buffer.Buffer()
    encode_int(out, value, 5, 0)
    let decoded = decode_int(out.to_bytes(), 5) catch { _ => fail("int") }
    assert_eq(decoded.0, value)
    assert_eq(decoded.1, out.length())
  }
}

///|
test "string literal round trip" {
  let out = @buffer.Buffer()
  encode_string(out, b"www.example.com")
  let r = decode_string(out.to_bytes()) catch { _ => fail("string") }
  assert_eq(r.0, b"www.example.com")
  assert_eq(r.1, out.length())
}

///|
test "huffman string literal has the H bit and rfc bytes" {
  let out = @buffer.Buffer()
  encode_string(out, b"www.example.com")
  // H=1, length 12, then the RFC 7541 C.4.1 bytes.
  assert_eq(
    out.to_bytes(),
    b"\x8c\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff",
  )
}

///|
test "a truncated string length is an error" {
  let r = try {
    ignore(decode_string(b"\x85ab"))
    false
  } catch {
    HpackError::Truncated => true
    _ => false
  }
  assert_true(r)
}
