///|
/// MD5 (RFC 1321).
///
/// MD5 is not a secure hash and is not used for anything Shanhai controls.
/// It is implemented because two protocols require it: PostgreSQL's legacy
/// `AuthenticationMD5Password` and MySQL's `mysql_native_password`. Those are
/// compatibility surfaces, not design choices, and both are documented as
/// legacy. Test vectors are the RFC's own.
pub fn md5(data : BytesView) -> Bytes {
  let h = Md5::new()
  h.update(data)
  h.finalize()
}

///|
/// Incremental MD5 state.
pub struct Md5 {
  mut a : UInt32
  mut b : UInt32
  mut c : UInt32
  mut d : UInt32
  mut length : UInt64
  block : FixedArray[Byte]
  mut block_len : Int32
}

///|
let md5_s : Array[Int32] = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9,
  14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
]

///|
let md5_k : Array[UInt32] = [
  0xd76aa478U, 0xe8c7b756U, 0x242070dbU, 0xc1bdceeeU, 0xf57c0fafU, 0x4787c62aU, 0xa8304613U,
  0xfd469501U, 0x698098d8U, 0x8b44f7afU, 0xffff5bb1U, 0x895cd7beU, 0x6b901122U, 0xfd987193U,
  0xa679438eU, 0x49b40821U, 0xf61e2562U, 0xc040b340U, 0x265e5a51U, 0xe9b6c7aaU, 0xd62f105dU,
  0x02441453U, 0xd8a1e681U, 0xe7d3fbc8U, 0x21e1cde6U, 0xc33707d6U, 0xf4d50d87U, 0x455a14edU,
  0xa9e3e905U, 0xfcefa3f8U, 0x676f02d9U, 0x8d2a4c8aU, 0xfffa3942U, 0x8771f681U, 0x6d9d6122U,
  0xfde5380cU, 0xa4beea44U, 0x4bdecfa9U, 0xf6bb4b60U, 0xbebfbc70U, 0x289b7ec6U, 0xeaa127faU,
  0xd4ef3085U, 0x04881d05U, 0xd9d4d039U, 0xe6db99e5U, 0x1fa27cf8U, 0xc4ac5665U, 0xf4292244U,
  0x432aff97U, 0xab9423a7U, 0xfc93a039U, 0x655b59c3U, 0x8f0ccc92U, 0xffeff47dU, 0x85845dd1U,
  0x6fa87e4fU, 0xfe2ce6e0U, 0xa3014314U, 0x4e0811a1U, 0xf7537e82U, 0xbd3af235U, 0x2ad7d2bbU,
  0xeb86d391U,
]

///|
pub fn Md5::new() -> Md5 {
  {
    a: 0x67452301U,
    b: 0xefcdab89U,
    c: 0x98badcfeU,
    d: 0x10325476U,
    length: 0UL,
    block: FixedArray::make(64, b'\x00'),
    block_len: 0,
  }
}

///|
pub fn Md5::update(self : Md5, data : BytesView) -> Unit {
  for byte in data {
    self.block[self.block_len] = byte
    self.block_len = self.block_len + 1
    self.length = self.length + 1UL
    if self.block_len == 64 {
      self.compress()
      self.block_len = 0
    }
  }
}

///|
pub fn Md5::finalize(self : Md5) -> Bytes {
  let bit_len = self.length * 8UL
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
  for i in 0..<8 {
    let shift = i * 8
    self.block[56 + i] = ((bit_len >> shift) & 0xFFUL).to_int().to_byte()
  }
  self.compress()
  let out = @buffer.Buffer(capacity=16)
  write_u32_le_md5(out, self.a)
  write_u32_le_md5(out, self.b)
  write_u32_le_md5(out, self.c)
  write_u32_le_md5(out, self.d)
  out.to_bytes()
}

///|
fn Md5::compress(self : Md5) -> Unit {
  let m = FixedArray::make(16, 0U)
  for i in 0..<16 {
    m[i] = self.block[i * 4].to_uint() |
      (self.block[i * 4 + 1].to_uint() << 8) |
      (self.block[i * 4 + 2].to_uint() << 16) |
      (self.block[i * 4 + 3].to_uint() << 24)
  }
  let mut a = self.a
  let mut b = self.b
  let mut c = self.c
  let mut d = self.d
  for i in 0..<64 {
    let (f, g) = if i < 16 {
      ((b & c) | ((b ^ 0xFFFFFFFFU) & d), i)
    } else if i < 32 {
      ((d & b) | ((d ^ 0xFFFFFFFFU) & c), (5 * i + 1) % 16)
    } else if i < 48 {
      (b ^ c ^ d, (3 * i + 5) % 16)
    } else {
      (c ^ (b | (d ^ 0xFFFFFFFFU)), 7 * i % 16)
    }
    let rotated = a + f + md5_k[i] + m[g]
    let shifted = rotate_left_u32(rotated, md5_s[i])
    let next = b + shifted
    a = d
    d = c
    c = b
    b = next
  }
  self.a = self.a + a
  self.b = self.b + b
  self.c = self.c + c
  self.d = self.d + d
}

///|
fn rotate_left_u32(x : UInt32, n : Int32) -> UInt32 {
  (x << n) | (x >> (32 - n))
}

///|
fn write_u32_le_md5(out : @buffer.Buffer, v : UInt32) -> Unit {
  out.write_byte((v & 0xFFU).to_byte())
  out.write_byte(((v >> 8) & 0xFFU).to_byte())
  out.write_byte(((v >> 16) & 0xFFU).to_byte())
  out.write_byte(((v >> 24) & 0xFFU).to_byte())
}

///|
test "md5 rfc 1321 vectors" {
  assert_eq(hex(md5(b"")), "d41d8cd98f00b204e9800998ecf8427e")
  assert_eq(hex(md5(b"a")), "0cc175b9c0f1b6a831c399e269772661")
  assert_eq(hex(md5(b"abc")), "900150983cd24fb0d6963f7d28e17f72")
  assert_eq(hex(md5(b"message digest")), "f96b697d7cb7938d525a2f31aaf161d0")
  assert_eq(
    hex(md5(b"abcdefghijklmnopqrstuvwxyz")),
    "c3fcd3d76192e4007dfb496cca67e13b",
  )
  assert_eq(
    hex(md5(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")),
    "d174ab98d277d9f5a5611c2c9f419d9f",
  )
}

///|
test "md5 incremental matches one shot" {
  let h = Md5::new()
  h.update(b"abc")
  h.update(b"def")
  assert_eq(hex(h.finalize()), hex(md5(b"abcdef")))
}
