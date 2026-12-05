///|
/// SHA-256 (FIPS 180-4).
///
/// Shanhai ships this for protocol use: AWS SigV4 hashes the payload and the
/// canonical request with it. It is incremental so the same state serves a
/// one-shot digest, a streamed body, and HMAC.
pub struct Sha256 {
  mut h0 : UInt32
  mut h1 : UInt32
  mut h2 : UInt32
  mut h3 : UInt32
  mut h4 : UInt32
  mut h5 : UInt32
  mut h6 : UInt32
  mut h7 : UInt32
  mut length : UInt64
  block : FixedArray[Byte]
  mut block_len : Int32
}

///|
let sha256_k : Array[UInt32] = [
  0x428a2f98U, 0x71374491U, 0xb5c0fbcfU, 0xe9b5dba5U, 0x3956c25bU, 0x59f111f1U, 0x923f82a4U,
  0xab1c5ed5U, 0xd807aa98U, 0x12835b01U, 0x243185beU, 0x550c7dc3U, 0x72be5d74U, 0x80deb1feU,
  0x9bdc06a7U, 0xc19bf174U, 0xe49b69c1U, 0xefbe4786U, 0x0fc19dc6U, 0x240ca1ccU, 0x2de92c6fU,
  0x4a7484aaU, 0x5cb0a9dcU, 0x76f988daU, 0x983e5152U, 0xa831c66dU, 0xb00327c8U, 0xbf597fc7U,
  0xc6e00bf3U, 0xd5a79147U, 0x06ca6351U, 0x14292967U, 0x27b70a85U, 0x2e1b2138U, 0x4d2c6dfcU,
  0x53380d13U, 0x650a7354U, 0x766a0abbU, 0x81c2c92eU, 0x92722c85U, 0xa2bfe8a1U, 0xa81a664bU,
  0xc24b8b70U, 0xc76c51a3U, 0xd192e819U, 0xd6990624U, 0xf40e3585U, 0x106aa070U, 0x19a4c116U,
  0x1e376c08U, 0x2748774cU, 0x34b0bcb5U, 0x391c0cb3U, 0x4ed8aa4aU, 0x5b9cca4fU, 0x682e6ff3U,
  0x748f82eeU, 0x78a5636fU, 0x84c87814U, 0x8cc70208U, 0x90befffaU, 0xa4506cebU, 0xbef9a3f7U,
  0xc67178f2U,
]

///|
pub fn Sha256::new() -> Sha256 {
  {
    h0: 0x6a09e667U,
    h1: 0xbb67ae85U,
    h2: 0x3c6ef372U,
    h3: 0xa54ff53aU,
    h4: 0x510e527fU,
    h5: 0x9b05688cU,
    h6: 0x1f83d9abU,
    h7: 0x5be0cd19U,
    length: 0UL,
    block: FixedArray::make(64, b'\x00'),
    block_len: 0,
  }
}

///|
pub fn Sha256::update(self : Sha256, data : BytesView) -> Unit {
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
/// Finish the digest. The state must not be reused.
pub fn Sha256::finalize(self : Sha256) -> Bytes {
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
    let shift = (7 - i) * 8
    self.block[56 + i] = ((bit_len >> shift) & 0xFFUL).to_int().to_byte()
  }
  self.compress()
  let out = FixedArray::make(32, b'\x00')
  for i in 0..<8 {
    let word = match i {
      0 => self.h0
      1 => self.h1
      2 => self.h2
      3 => self.h3
      4 => self.h4
      5 => self.h5
      6 => self.h6
      _ => self.h7
    }
    out[i * 4] = (word >> 24).reinterpret_as_int().to_byte()
    out[i * 4 + 1] = ((word >> 16) & 0xFFU).reinterpret_as_int().to_byte()
    out[i * 4 + 2] = ((word >> 8) & 0xFFU).reinterpret_as_int().to_byte()
    out[i * 4 + 3] = (word & 0xFFU).reinterpret_as_int().to_byte()
  }
  Bytes::from_array(out)
}

///|
fn rotr(x : UInt32, n : Int32) -> UInt32 {
  (x >> n) | (x << (32 - n))
}

///|
fn Sha256::compress(self : Sha256) -> Unit {
  let w : FixedArray[UInt32] = FixedArray::make(64, 0U)
  for i in 0..<16 {
    w[i] = (self.block[i * 4].to_uint() << 24) |
      (self.block[i * 4 + 1].to_uint() << 16) |
      (self.block[i * 4 + 2].to_uint() << 8) |
      self.block[i * 4 + 3].to_uint()
  }
  for i in 16..<64 {
    let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
    let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
    w[i] = w[i - 16] + s0 + w[i - 7] + s1
  }
  let mut a = self.h0
  let mut b = self.h1
  let mut c = self.h2
  let mut d = self.h3
  let mut e = self.h4
  let mut f = self.h5
  let mut g = self.h6
  let mut h = self.h7
  for i in 0..<64 {
    let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
    let ch = (e & f) ^ ((e ^ 0xFFFFFFFFU) & g)
    let temp1 = h + s1 + ch + sha256_k[i] + w[i]
    let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
    let maj = (a & b) ^ (a & c) ^ (b & c)
    let temp2 = s0 + maj
    h = g
    g = f
    f = e
    e = d + temp1
    d = c
    c = b
    b = a
    a = temp1 + temp2
  }
  self.h0 = self.h0 + a
  self.h1 = self.h1 + b
  self.h2 = self.h2 + c
  self.h3 = self.h3 + d
  self.h4 = self.h4 + e
  self.h5 = self.h5 + f
  self.h6 = self.h6 + g
  self.h7 = self.h7 + h
}

///|
/// One-shot SHA-256.
pub fn sha256(data : BytesView) -> Bytes {
  let h = Sha256::new()
  h.update(data)
  h.finalize()
}

///|
test "sha256 empty" {
  assert_eq(
    hex(sha256(b"")),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
}

///|
test "sha256 abc" {
  assert_eq(
    hex(sha256(b"abc")),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
}

///|
test "sha256 two blocks" {
  assert_eq(
    hex(sha256(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
}

///|
test "sha256 incremental matches one shot" {
  let text = "the quick brown fox jumps over the lazy dog"
  let h = Sha256::new()
  h.update(@utf8.encode(text[0:10]))
  h.update(@utf8.encode(text[10:]))
  assert_eq(hex(h.finalize()), hex(sha256(@utf8.encode(text))))
}
