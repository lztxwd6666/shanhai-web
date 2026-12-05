///|
/// SHA-1 (FIPS 180-4).
///
/// Shanhai ships this for two protocol uses that require SHA-1 by name:
/// the WebSocket opening handshake (RFC 6455 §4.2.2) and HMAC-SHA1 for
/// `websocket`-adjacent tooling. It is **not** offered as a password hash or a
/// general-purpose digest: those should use SHA-256.
///
/// The implementation is incremental so the same state serves one-shot and
/// streaming callers.

///|
/// The SHA-1 state: five 32-bit words and a 64-bit byte counter.
pub struct Sha1 {
  mut h0 : UInt32
  mut h1 : UInt32
  mut h2 : UInt32
  mut h3 : UInt32
  mut h4 : UInt32
  /// Bytes fed so far.
  mut length : UInt64
  /// Partial block, always fewer than 64 bytes.
  block : FixedArray[Byte]
  mut block_len : Int32
}

///|
pub fn Sha1::new() -> Sha1 {
  {
    h0: 0x67452301,
    h1: 0xEFCDAB89,
    h2: 0x98BADCFE,
    h3: 0x10325476,
    h4: 0xC3D2E1F0,
    length: 0UL,
    block: FixedArray::make(64, b'\x00'),
    block_len: 0,
  }
}

///|
/// Feed bytes into the hash.
pub fn Sha1::update(self : Sha1, data : BytesView) -> Unit {
  for b in data {
    self.block[self.block_len] = b
    self.block_len = self.block_len + 1
    self.length = self.length + 1UL
    if self.block_len == 64 {
      self.compress()
      self.block_len = 0
    }
  }
}

///|
/// Finish the hash and return the 20-byte digest. The state must not be reused.
pub fn Sha1::finalize(self : Sha1) -> Bytes {
  let bit_len = self.length * 8UL
  // Append 0x80 then zero padding until 56 bytes mod 64.
  self.block[self.block_len] = b'\x80'
  self.block_len = self.block_len + 1
  if self.block_len > 56 {
    while self.block_len < 64 {
      self.block[self.block_len] = b'\x00'
      self.block_len = self.block_len + 1
    }
    self.compress()
    self.block_len = 0
  }
  while self.block_len < 56 {
    self.block[self.block_len] = b'\x00'
    self.block_len = self.block_len + 1
  }
  // Big-endian length.
  for i in 0..<8 {
    let shift = (7 - i) * 8
    self.block[56 + i] = ((bit_len >> shift) & 0xFFUL).to_int().to_byte()
  }
  self.compress()
  let out = FixedArray::make(20, b'\x00')
  write_be32(out, 0, self.h0)
  write_be32(out, 4, self.h1)
  write_be32(out, 8, self.h2)
  write_be32(out, 12, self.h3)
  write_be32(out, 16, self.h4)
  Bytes::from_array(out)
}

///|
fn write_be32(out : FixedArray[Byte], offset : Int32, v : UInt32) -> Unit {
  out[offset] = (v >> 24).reinterpret_as_int().to_byte()
  out[offset + 1] = ((v >> 16) & 0xFFU).reinterpret_as_int().to_byte()
  out[offset + 2] = ((v >> 8) & 0xFFU).reinterpret_as_int().to_byte()
  out[offset + 3] = (v & 0xFFU).reinterpret_as_int().to_byte()
}

///|
fn read_be32(block : FixedArray[Byte], offset : Int32) -> UInt32 {
  (block[offset].to_uint() << 24) |
  (block[offset + 1].to_uint() << 16) |
  (block[offset + 2].to_uint() << 8) |
  block[offset + 3].to_uint()
}

///|
fn Sha1::compress(self : Sha1) -> Unit {
  let w : FixedArray[UInt32] = FixedArray::make(80, 0)
  for i in 0..<16 {
    w[i] = read_be32(self.block, i * 4)
  }
  for i in 16..<80 {
    let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
    w[i] = (x << 1) | (x >> 31)
  }
  let mut a = self.h0
  let mut b = self.h1
  let mut c = self.h2
  let mut d = self.h3
  let mut e = self.h4
  for i in 0..<80 {
    let f = match i {
      0..<=19 => (b & c) | ((b ^ 0xFFFFFFFFU) & d)
      20..<=39 => b ^ c ^ d
      40..<=59 => (b & c) | (b & d) | (c & d)
      _ => b ^ c ^ d
    }
    let k = match i {
      0..<=19 => 0x5A827999U
      20..<=39 => 0x6ED9EBA1U
      40..<=59 => 0x8F1BBCDCU
      _ => 0xCA62C1D6U
    }
    let temp = rotl(a, 5) + f + e + k + w[i]
    e = d
    d = c
    c = rotl(b, 30)
    b = a
    a = temp
  }
  self.h0 = self.h0 + a
  self.h1 = self.h1 + b
  self.h2 = self.h2 + c
  self.h3 = self.h3 + d
  self.h4 = self.h4 + e
}

///|
/// Rotate a 32-bit word left by `n` bits.
fn rotl(x : UInt32, n : Int32) -> UInt32 {
  (x << n) | (x >> (32 - n))
}

///|
/// One-shot SHA-1.
pub fn sha1(data : BytesView) -> Bytes {
  let h = Sha1::new()
  h.update(data)
  h.finalize()
}

///|
/// Lower-case hex rendering of a digest.
pub fn hex(bytes : BytesView) -> String {
  let digits = "0123456789abcdef"
  let out = @buffer.Buffer()
  for b in bytes {
    let v = b.to_int()
    out.write_byte(digits[v / 16].to_int().to_byte())
    out.write_byte(digits[v % 16].to_int().to_byte())
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
test "sha1 empty" {
  assert_eq(hex(sha1(b"")), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
}

///|
test "sha1 abc" {
  assert_eq(hex(sha1(b"abc")), "a9993e364706816aba3e25717850c26c9cd0d89d")
}

///|
test "sha1 two-block" {
  assert_eq(
    hex(sha1(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")),
    "84983e441c3bd26ebaae4aa1f95129e5e54670f1",
  )
}

///|
test "sha1 million a" {
  let h = Sha1::new()
  let chunk = @utf8.encode("a".repeat(1000))
  for _ in 0..<1000 {
    h.update(chunk)
  }
  assert_eq(hex(h.finalize()), "34aa973cd4c4daa4f61eeb2bdbad27316534016f")
}

///|
test "sha1 single block boundary" {
  assert_eq(
    hex(sha1(@utf8.encode("a".repeat(55)))),
    "c1c8bbdc22796e28c0e15163d20899b65621d65a",
  )
  assert_eq(
    hex(sha1(@utf8.encode("a".repeat(56)))),
    "c2db330f6083854c99d4b5bfb6e8f29f201be699",
  )
  assert_eq(
    hex(sha1(@utf8.encode("a".repeat(64)))),
    "0098ba824b5c16427bd7a1122a5a442a25ec644d",
  )
  assert_eq(
    hex(sha1(@utf8.encode("a".repeat(119)))),
    "ee971065aaa017e0632a8ca6c77bb3bf8b1dfc56",
  )
}

///|
test "sha1 incremental equals one shot" {
  let text = "the quick brown fox jumps over the lazy dog"
  let h = Sha1::new()
  h.update(@utf8.encode(text[0:10]))
  h.update(@utf8.encode(text[10:]))
  assert_eq(hex(h.finalize()), hex(sha1(@utf8.encode(text))))
}
