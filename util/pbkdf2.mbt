///|
/// PBKDF2-HMAC-SHA256 (RFC 8018).
///
/// One key-derivation function serves two callers: password hashing
/// (`util/password.mbt`) and SCRAM-SHA-256 for PostgreSQL. Keeping one
/// implementation means one place to audit and one set of vectors to check.
pub fn pbkdf2_sha256(
  password : BytesView,
  salt : BytesView,
  iterations : Int32,
  dk_len : Int32,
) -> Bytes {
  let h_len = 32
  // The block index is a 4-byte big-endian counter starting at 1.
  let out = @buffer.Buffer(capacity=dk_len)
  let blocks = (dk_len + h_len - 1) / h_len
  for block in 1..<=blocks {
    let counter = Bytes::from_array([
      ((block >> 24) & 0xFF).to_byte(),
      ((block >> 16) & 0xFF).to_byte(),
      ((block >> 8) & 0xFF).to_byte(),
      (block & 0xFF).to_byte(),
    ])
    let u_init = @buffer.Buffer(capacity=salt.length() + 4)
    u_init.write_bytesview(salt)
    u_init.write_bytesview(counter)
    let mut u = hmac_sha256(password, u_init.to_bytes())
    let acc = @buffer.Buffer(capacity=h_len)
    acc.write_bytesview(u)
    let mut n = 1
    while n < iterations {
      u = hmac_sha256(password, u)
      let previous = acc.to_bytes()
      acc.reset()
      for i in 0..<h_len {
        acc.write_byte((previous[i].to_int() ^ u[i].to_int()).to_byte())
      }
      n = n + 1
    }
    out.write_bytesview(acc.to_bytes())
  }
  // The last block may overshoot `dk_len`; truncate to the requested length.
  out.to_bytes()[:dk_len].to_owned()
}

///|
test "pbkdf2 rfc 8018 sha256 vector, one iteration" {
  assert_eq(
    hex(pbkdf2_sha256(b"password", b"salt", 1, 32)),
    "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
  )
}

///|
test "pbkdf2 sha256 vector, two iterations" {
  assert_eq(
    hex(pbkdf2_sha256(b"password", b"salt", 2, 32)),
    "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43",
  )
}

///|
test "pbkdf2 sha256 vector, 4096 iterations" {
  assert_eq(
    hex(pbkdf2_sha256(b"password", b"salt", 4096, 32)),
    "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a",
  )
}

///|
test "pbkdf2 sha256 vector, long salt and 40-byte output" {
  assert_eq(
    hex(
      pbkdf2_sha256(
        b"password",
        @utf8.encode("saltsaltsaltsaltsaltsaltsaltsaltsalt" + "salt"),
        1000,
        40,
      ),
    ),
    "369601abba052684193f0b1583c84d95cd2bcf44fe76b2eb7daa4976ec17070b" +
    "168ff300cdb2dea1",
  )
}
