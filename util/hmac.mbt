///|
/// HMAC-SHA1 (RFC 2104).
///
/// The signed-session cookie used this before it moved to HMAC-SHA256; this
/// function remains so a verifier can reproduce the legacy format in order to
/// reject it, and as the SHA-1 HMAC a WebSocket handshake or an older
/// integration may need. New code should use `hmac_sha256`.
///
/// The key is hashed first when it is longer than the block size, per the spec.
pub fn hmac_sha1(key : BytesView, message : BytesView) -> Bytes {
  let block : FixedArray[Byte] = FixedArray::make(64, b'\x00')
  let key_bytes = if key.length() > 64 { sha1(key) } else { key.to_owned() }
  for i in 0..<key_bytes.length() {
    block[i] = key_bytes[i]
  }
  let ipad : FixedArray[Byte] = FixedArray::make(64, b'\x00')
  let opad : FixedArray[Byte] = FixedArray::make(64, b'\x00')
  for i in 0..<64 {
    ipad[i] = ((block[i].to_int() ^ 0x36) & 0xFF).to_byte()
    opad[i] = ((block[i].to_int() ^ 0x5C) & 0xFF).to_byte()
  }
  let inner = Sha1::new()
  inner.update(Bytes::from_array(ipad))
  inner.update(message)
  let inner_digest = inner.finalize()
  let outer = Sha1::new()
  outer.update(Bytes::from_array(opad))
  outer.update(inner_digest)
  outer.finalize()
}

///|
/// Constant-time comparison of two byte strings.
///
/// Length is compared first (which leaks length only, not content); the content
/// comparison always touches every byte of the shorter value so timing does not
/// reveal the first differing position.
pub fn constant_time_eq(a : BytesView, b : BytesView) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut diff = 0
  for i in 0..<a.length() {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
}

///|
test "hmac sha1 rfc 2202" {
  // RFC 2202 test case 1.
  assert_eq(
    hex(
      hmac_sha1(
        @utf8.encode("key"),
        @utf8.encode("The quick brown fox jumps over the lazy dog"),
      ),
    ),
    "de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9",
  )
}

///|
test "hmac sha1 long key" {
  // Key longer than the block size is hashed first.
  let key = @utf8.encode(
    "0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789",
  )
  let mac = hmac_sha1(key, b"message")
  assert_eq(mac.length(), 20)
}

///|
test "hmac differs by key" {
  let a = hmac_sha1(b"k1", b"msg")
  let b = hmac_sha1(b"k2", b"msg")
  assert_false(constant_time_eq(a, b))
}

///|
test "constant time eq" {
  assert_true(constant_time_eq(b"abc", b"abc"))
  assert_false(constant_time_eq(b"abc", b"abd"))
  assert_false(constant_time_eq(b"abc", b"ab"))
}
