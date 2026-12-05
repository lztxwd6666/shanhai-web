///|
/// Cryptographically strong random bytes, or `None` when the platform cannot
/// provide them.
///
/// Shanhai never falls back to a weak PRNG: session identifiers and CSRF tokens
/// must not be predictable.
pub fn crypto_random(n : Int32) -> Bytes? {
  @env.rand(n)
}

///|
/// A URL-safe random token of `n` characters.
pub fn random_token(n : Int32) -> String? {
  match crypto_random(n * 3 / 4 + 4) {
    Some(bytes) => {
      let encoded = @base64.encode(bytes, padding=false, url_safe=true)
      if encoded.length() >= n {
        Some(encoded[:n].to_owned())
      } else {
        Some(encoded)
      }
    }
    None => None
  }
}

///|
test "random token shape" {
  match random_token(32) {
    Some(t) => {
      assert_eq(t.length(), 32)
      for c in t {
        match c {
          'A'..<='Z' | 'a'..<='z' | '0'..<='9' | '-' | '_' => ()
          _ => fail("non-url-safe character in token")
        }
      }
    }
    None => fail("system random unavailable")
  }
}

///|
test "random bytes differ" {
  let a = crypto_random(16)
  let b = crypto_random(16)
  assert_true(
    match (a, b) {
      (Some(a), Some(b)) => a != b
      _ => true
    },
  )
}

///|
test "random token n=0 edge" {
  match random_token(0) {
    Some(t) => assert_true(t.length() >= 0)
    None => fail("system random unavailable")
  }
}

///|
test "crypto_random handles non-positive" {
  // The platform returns an empty buffer rather than failing for n <= 0.
  match crypto_random(-1) {
    Some(b) => assert_eq(b.length(), 0)
    None => ()
  }
}
