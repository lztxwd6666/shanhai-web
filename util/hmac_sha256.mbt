///|
/// HMAC-SHA256 (RFC 2104), the MAC SigV4 uses.
pub fn hmac_sha256(key : BytesView, message : BytesView) -> Bytes {
  let block : FixedArray[Byte] = FixedArray::make(64, b'\x00')
  let key_bytes = if key.length() > 64 { sha256(key) } else { key.to_owned() }
  for i in 0..<key_bytes.length() {
    block[i] = key_bytes[i]
  }
  let ipad : FixedArray[Byte] = FixedArray::make(64, b'\x00')
  let opad : FixedArray[Byte] = FixedArray::make(64, b'\x00')
  for i in 0..<64 {
    ipad[i] = ((block[i].to_int() ^ 0x36) & 0xFF).to_byte()
    opad[i] = ((block[i].to_int() ^ 0x5C) & 0xFF).to_byte()
  }
  let inner = Sha256::new()
  inner.update(Bytes::from_array(ipad))
  inner.update(message)
  let outer = Sha256::new()
  outer.update(Bytes::from_array(opad))
  outer.update(inner.finalize())
  outer.finalize()
}

///|
test "hmac sha256 rfc 4231 case 1" {
  assert_eq(
    hex(
      hmac_sha256(
        @utf8.encode("key"),
        @utf8.encode("The quick brown fox jumps over the lazy dog"),
      ),
    ),
    "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8",
  )
}

///|
test "hmac sha256 with a short key" {
  assert_eq(
    hex(hmac_sha256(b"0123456789", b"hello")),
    "a759758203bf09900d030a0bfca3034dadca48c4d09d02774efebb644f525d94",
  )
}
