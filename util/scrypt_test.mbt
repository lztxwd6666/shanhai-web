///|
/// RFC 7914 scrypt test vectors. These are the only way to know the Salsa20/8
/// core and ROMix agree with every other implementation; a round trip through a
/// wrong core would still pass.

///|
test "scrypt rfc 7914 vector 1 (empty password and salt)" {
  let got = scrypt(b"", b"", 16, 1, 1, 64) catch { _ => fail("scrypt") }
  assert_eq(
    hex(got),
    "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442" +
    "fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906",
  )
}

///|
test "scrypt rfc 7914 vector 2 (password NaCl)" {
  let got = scrypt(b"password", b"NaCl", 1024, 8, 16, 64) catch {
    _ => fail("scrypt")
  }
  assert_eq(
    hex(got),
    "fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b373162" +
    "2eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640",
  )
}

///|
test "scrypt rfc 7914 vector 3 (pleaseletmein)" {
  let got = scrypt(b"pleaseletmein", b"SodiumChloride", 16384, 8, 1, 64) catch {
    _ => fail("scrypt")
  }
  assert_eq(
    hex(got),
    "7023bdcb3afd7348461c06cd81fd38ebfda8fbba904f8e3ea9b543f6545da1f2" +
    "d5432955613f0fcf62d49705242a9af9e61e85dc0d651e40dfcf017b45575887",
  )
}

///|
test "scrypt rejects a non-power-of-two N" {
  let r = try {
    ignore(scrypt(b"p", b"s", 1000, 8, 1, 32))
    false
  } catch {
    ScryptError::InvalidParameter(_) => true
  }
  assert_true(r)
}

///|
test "scrypt rejects excessive N and memory/work parameters before deriving" {
  for
    (n, r, p) in [
      (2_097_152, 1, 1),
      (1_073_741_824, 1, 1),
      (1_048_576, 64, 1),
      (32_768, 8, 9),
      (1, 1, 1),
      (16, 0, 1),
      (16, 1, 17),
      (16, 65, 1),
    ] {
    let rejected = try {
      ignore(scrypt(b"p", b"s", n, r, p, 32))
      false
    } catch {
      ScryptError::InvalidParameter(_) => true
    }
    assert_true(rejected, msg="expected invalid parameter rejection")
  }
}
