///|
/// scrypt (RFC 7914).
///
/// scrypt is memory-hard: an attacker's ASIC or GPU gains far less than against
/// PBKDF2 because every guess needs the same large array. Shanhai ships it
/// because a password store must not hand attackers a cheap hash.
///
/// Parameters are `N` (CPU/memory cost, a power of two), `r` (block size) and
/// `p` (parallelism). `scrypt_hash` fixes them at the RFC's interactive values
/// and stores them, with the salt, inside the produced string, so verification
/// never has to guess.

///|
/// One `BlockMix` round (RFC 7914 §4).
fn scrypt_block_mix(b : Bytes, r : Int32) -> Bytes {
  // One "word" here is a 64-byte Salsa chunk, so a block of `2r` words is
  // `128r` bytes.
  let chunk = 64
  let mut x = b[chunk * (2 * r - 1):chunk * 2 * r].to_owned()
  let out = @buffer.Buffer(capacity=chunk * 2 * r)
  let y = @buffer.Buffer(capacity=chunk * r)
  for i in 0..<(2 * r) {
    let xi = b[chunk * i:chunk * (i + 1)]
    let mixed = salsa20_8(xor_bytes(x, xi))
    x = mixed
    if i % 2 == 0 {
      // Even blocks go to the first half.
      out.write_bytesview(mixed)
    } else {
      y.write_bytesview(mixed)
    }
  }
  out.write_bytesview(y.to_bytes())
  out.to_bytes()
}

///|
fn xor_bytes(a : BytesView, b : BytesView) -> Bytes {
  let out = @buffer.Buffer(capacity=a.length())
  for i in 0..<a.length() {
    out.write_byte((a[i].to_int() ^ b[i].to_int()).to_byte())
  }
  out.to_bytes()
}

///|
/// The Salsa20/8 core (RFC 7914 §3), operating on a 64-byte block.
fn salsa20_8(input : BytesView) -> Bytes {
  let x = FixedArray::make(16, 0)
  let orig = FixedArray::make(16, 0)
  for i in 0..<16 {
    x[i] = read_u32_le(input, i * 4)
    orig[i] = x[i]
  }
  for _ in 0..<4 {
    // Column round.
    x[4] = x[4] ^ rotate_left(x[0] + x[12], 7)
    x[8] = x[8] ^ rotate_left(x[4] + x[0], 9)
    x[12] = x[12] ^ rotate_left(x[8] + x[4], 13)
    x[0] = x[0] ^ rotate_left(x[12] + x[8], 18)
    x[9] = x[9] ^ rotate_left(x[5] + x[1], 7)
    x[13] = x[13] ^ rotate_left(x[9] + x[5], 9)
    x[1] = x[1] ^ rotate_left(x[13] + x[9], 13)
    x[5] = x[5] ^ rotate_left(x[1] + x[13], 18)
    x[14] = x[14] ^ rotate_left(x[10] + x[6], 7)
    x[2] = x[2] ^ rotate_left(x[14] + x[10], 9)
    x[6] = x[6] ^ rotate_left(x[2] + x[14], 13)
    x[10] = x[10] ^ rotate_left(x[6] + x[2], 18)
    x[3] = x[3] ^ rotate_left(x[15] + x[11], 7)
    x[7] = x[7] ^ rotate_left(x[3] + x[15], 9)
    x[11] = x[11] ^ rotate_left(x[7] + x[3], 13)
    x[15] = x[15] ^ rotate_left(x[11] + x[7], 18)
    // Row round.
    x[1] = x[1] ^ rotate_left(x[0] + x[3], 7)
    x[2] = x[2] ^ rotate_left(x[1] + x[0], 9)
    x[3] = x[3] ^ rotate_left(x[2] + x[1], 13)
    x[0] = x[0] ^ rotate_left(x[3] + x[2], 18)
    x[6] = x[6] ^ rotate_left(x[5] + x[4], 7)
    x[7] = x[7] ^ rotate_left(x[6] + x[5], 9)
    x[4] = x[4] ^ rotate_left(x[7] + x[6], 13)
    x[5] = x[5] ^ rotate_left(x[4] + x[7], 18)
    x[11] = x[11] ^ rotate_left(x[10] + x[9], 7)
    x[8] = x[8] ^ rotate_left(x[11] + x[10], 9)
    x[9] = x[9] ^ rotate_left(x[8] + x[11], 13)
    x[10] = x[10] ^ rotate_left(x[9] + x[8], 18)
    x[12] = x[12] ^ rotate_left(x[15] + x[14], 7)
    x[13] = x[13] ^ rotate_left(x[12] + x[15], 9)
    x[14] = x[14] ^ rotate_left(x[13] + x[12], 13)
    x[15] = x[15] ^ rotate_left(x[14] + x[13], 18)
  }
  let out = @buffer.Buffer(capacity=64)
  for i in 0..<16 {
    write_u32_le(out, x[i] + orig[i])
  }
  out.to_bytes()
}

///|
fn rotate_left(x : Int32, n : Int32) -> Int32 {
  // Int32 rotates are done on UInt32 to keep the shift unsigned.
  let u = x.reinterpret_as_uint()
  ((u << n) | (u >> (32 - n))).reinterpret_as_int()
}

///|
fn read_u32_le(b : BytesView, off : Int32) -> Int32 {
  let u = b[off].to_uint() |
    (b[off + 1].to_uint() << 8) |
    (b[off + 2].to_uint() << 16) |
    (b[off + 3].to_uint() << 24)
  u.reinterpret_as_int()
}

///|
fn write_u32_le(out : @buffer.Buffer, v : Int32) -> Unit {
  let u = v.reinterpret_as_uint()
  out.write_byte((u & 0xFFU).to_byte())
  out.write_byte(((u >> 8) & 0xFFU).to_byte())
  out.write_byte(((u >> 16) & 0xFFU).to_byte())
  out.write_byte(((u >> 24) & 0xFFU).to_byte())
}

///|
/// `ROMix` (RFC 7914 §5): fill an `N`-entry table of `X`, then walk it.
fn scrypt_romix(block : Bytes, n : Int32, r : Int32) -> Bytes {
  let block_len = 128 * r
  let mut x = block
  let v = FixedArray::make(n, b"")
  for i in 0..<n {
    v[i] = x
    x = scrypt_block_mix(x, r)
  }
  for _ in 0..<n {
    let integer = read_u32_le(x, block_len - 64) % n
    let j = if integer < 0 { integer + n } else { integer }
    x = scrypt_block_mix(xor_bytes(x, v[j]), r)
  }
  x
}

///|
/// scrypt key derivation (RFC 7914 §6).
///
/// `N` must be a power of two greater than one; `p` and `r` must be positive.
/// A caller that supplies a bad parameter gets `Err` rather than a panic,
/// because a password hash may receive its parameters from storage.
/// Maximum supported scrypt N. Together with the block/work caps below this
/// keeps a stored hash or caller-supplied parameter set from turning password
/// verification into an unbounded allocation or CPU loop.
pub let max_scrypt_n : Int32 = 1_048_576

///|
/// Maximum `N * r` blocks (each 128 bytes): at most 128 MiB of ROMix memory.
pub let max_scrypt_memory_blocks : Int64 = 1_048_576L

///|
/// Maximum `N * r * p` block-mix work units (about 16x the default cost).
pub let max_scrypt_work_blocks : Int64 = 2_097_152L

///|
pub fn scrypt(
  password : BytesView,
  salt : BytesView,
  n : Int32,
  r : Int32,
  p : Int32,
  dk_len : Int32,
) -> Bytes raise ScryptError {
  if n <= 1 || (n & (n - 1)) != 0 {
    raise ScryptError::InvalidParameter(
      "N must be a power of two greater than 1",
    )
  }
  if n > max_scrypt_n {
    raise ScryptError::InvalidParameter("N exceeds the supported maximum")
  }
  if r <= 0 || p <= 0 {
    raise ScryptError::InvalidParameter("r and p must be positive")
  }
  if r > 64 || p > 16 {
    raise ScryptError::InvalidParameter("parameters exceed the supported range")
  }
  // PBKDF2(password, salt, 1) expands the password to `p * 128 * r` bytes, and
  // ROMix allocates `N * 128 * r` bytes. Bound both memory and total work
  // before allocating so malicious stored PHC parameters cannot force an OOM.
  let n64 = n.to_int64()
  if n64 * r.to_int64() > max_scrypt_memory_blocks {
    raise ScryptError::InvalidParameter(
      "memory cost exceeds the supported maximum",
    )
  }
  if n64 * r.to_int64() * p.to_int64() > max_scrypt_work_blocks {
    raise ScryptError::InvalidParameter(
      "work factor exceeds the supported maximum",
    )
  }
  let block_len = 128 * r
  let b = pbkdf2_sha256(password, salt, 1, p * block_len)
  let blocks = @buffer.Buffer(capacity=p * block_len)
  for i in 0..<p {
    let mixed = scrypt_romix(
      b[block_len * i:block_len * (i + 1)].to_owned(),
      n,
      r,
    )
    blocks.write_bytesview(mixed)
  }
  pbkdf2_sha256(password, blocks.to_bytes(), 1, dk_len)
}

///|
/// scrypt parameter errors.
#derive(Debug)
pub(all) suberror ScryptError {
  /// A parameter was out of range or not a power of two.
  InvalidParameter(String)
}
