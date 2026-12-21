///|
/// Password hashing.
///
/// A password store needs three properties: a slow hash (so a leaked database
/// is expensive to attack), a per-password salt (so one rainbow table does not
/// cover every user), and a self-describing format (so parameters can be raised
/// later without breaking old hashes).
///
/// The format follows the PHC string convention:
///
/// ```text
/// $scrypt$n=16384,r=8,p=1$<salt>$<hash>
/// ```
///
/// Salt and hash are base64 without padding. Storing the parameters makes a
/// cost increase a one-line change on the write path: old hashes keep verifying,
/// and a `needs_rehash` check upgrades them on the next successful login.
///
/// Parameter choice: `N=16384, r=8, p=1` is the RFC's interactive setting and
/// costs about 16 MiB and one CPU-second per hash on a typical server. Raise `N`
/// as hardware improves; the format carries it.

///|
/// The default cost parameters for new hashes.
pub let default_scrypt_n : Int32 = 16384

///|
pub let default_scrypt_r : Int32 = 8

///|
pub let default_scrypt_p : Int32 = 1

///|
/// Errors from hashing or verifying a password.
#derive(Debug)
pub(all) suberror PasswordError {
  /// The stored hash could not be parsed.
  MalformedHash(String)
  /// The underlying scrypt parameters were rejected.
  Scrypt(ScryptError)
}

///|
/// Hash `password`, producing a self-describing string.
///
/// A fresh 16-byte salt comes from the CSPRNG; two calls with the same password
/// never produce the same output.
pub fn hash_password(password : String) -> String raise PasswordError {
  hash_password_with(
    password,
    n=default_scrypt_n,
    r=default_scrypt_r,
    p=default_scrypt_p,
  )
}

///|
/// Hash with explicit parameters (tests and deliberate cost changes).
pub fn hash_password_with(
  password : String,
  n~ : Int32,
  r~ : Int32,
  p~ : Int32,
) -> String raise PasswordError {
  let salt = match crypto_random(16) {
    Some(bytes) => bytes
    None => raise PasswordError::MalformedHash("no entropy source available")
  }
  let digest = scrypt(@utf8.encode(password), salt, n, r, p, 32) catch {
    err => raise PasswordError::Scrypt(err)
  }
  let salt_text = @base64.encode(salt, padding=false)
  let digest_text = @base64.encode(digest, padding=false)
  "$scrypt$n=\{n},r=\{r},p=\{p}$\{salt_text}$\{digest_text}"
}

///|
/// Verify `password` against a string produced by `hash_password`.
///
/// The comparison is constant-time, so a wrong password cannot be narrowed by
/// timing how early the comparison fails.
///
/// A malformed stored value raises rather than returning `false`: a corrupt
/// database row is an operational problem, not a failed login, and must not be
/// reported as one.
pub fn verify_password(
  password : String,
  stored : String,
) -> Bool raise PasswordError {
  let parsed = parse_phc(stored)
  let (n, r, p, salt, expected) = parsed
  let digest = scrypt(@utf8.encode(password), salt, n, r, p, expected.length()) catch {
    err => raise PasswordError::Scrypt(err)
  }
  constant_time_eq(digest, expected)
}

///|
/// Whether `stored` was produced with weaker parameters than the current
/// defaults, so a successful login should transparently re-hash.
pub fn needs_rehash(stored : String) -> Bool {
  let parsed = parse_phc(stored) catch { _ => return true }
  let (n, r, p, _, _) = parsed
  n < default_scrypt_n || r < default_scrypt_r || p < default_scrypt_p
}

///|
fn parse_phc(
  stored : String,
) -> (Int32, Int32, Int32, Bytes, Bytes) raise PasswordError {
  // Split `$scrypt$params$salt$hash` on `$`. `String::split` on the leading `$`
  // yields an empty first part.
  let parts = stored.split("$").collect()
  guard parts.length() == 5 && parts[1] == "scrypt" else {
    raise PasswordError::MalformedHash("not a shanhai scrypt hash")
  }
  let mut n = 0
  let mut r = 0
  let mut p = 0
  for field in parts[2].split(",") {
    let pair = field.split("=").collect()
    guard pair.length() == 2 else {
      raise PasswordError::MalformedHash("bad parameter list")
    }
    let key = pair[0]
    let value = pair[1]
    if key == "n" {
      n = @string.parse_int(value) catch {
        _ => raise PasswordError::MalformedHash("bad n")
      }
    } else if key == "r" {
      r = @string.parse_int(value) catch {
        _ => raise PasswordError::MalformedHash("bad r")
      }
    } else if key == "p" {
      p = @string.parse_int(value) catch {
        _ => raise PasswordError::MalformedHash("bad p")
      }
    }
  }
  if n == 0 || r == 0 || p == 0 {
    raise PasswordError::MalformedHash("missing scrypt parameter")
  }
  let salt = @base64.decode(parts[3], ignore_whitespace=false) catch {
    _ => raise PasswordError::MalformedHash("bad salt")
  }
  let digest = @base64.decode(parts[4], ignore_whitespace=false) catch {
    _ => raise PasswordError::MalformedHash("bad digest")
  }
  // A PHC string with an empty digest would make `verify_password` derive zero
  // bytes and compare `b"" == b""`, authenticating *any* password. A truncated
  // digest has the same effect at reduced strength. `hash_password` always
  // derives 32 bytes, so require exactly that and a non-empty salt.
  if salt.length() == 0 {
    raise PasswordError::MalformedHash("empty salt")
  }
  if digest.length() != 32 {
    raise PasswordError::MalformedHash("digest must be 32 bytes")
  }
  (n, r, p, salt, digest)
}

///|
test "hash and verify round trip" {
  let stored = hash_password_with(
    "correct horse battery staple",
    n=16,
    r=1,
    p=1,
  ) catch {
    _ => fail("hash")
  }
  assert_true(stored.has_prefix("$scrypt$n=16,r=1,p=1$"))
  assert_true(
    verify_password("correct horse battery staple", stored) catch {
      _ => fail("verify")
    },
  )
  assert_false(
    verify_password("wrong password", stored) catch {
      _ => fail("verify2")
    },
  )
}

///|
test "two hashes of the same password differ" {
  let a = hash_password_with("same", n=16, r=1, p=1) catch { _ => fail("a") }
  let b = hash_password_with("same", n=16, r=1, p=1) catch { _ => fail("b") }
  assert_true(a != b)
  assert_true(verify_password("same", a) catch { _ => fail("va") })
  assert_true(verify_password("same", b) catch { _ => fail("vb") })
}

///|
test "a malformed hash is rejected, not treated as a failed login" {
  let r = try {
    ignore(verify_password("x", "not-a-hash"))
    false
  } catch {
    PasswordError::MalformedHash(_) => true
    _ => false
  }
  assert_true(r)
}

///|
test "needs_rehash detects weak parameters" {
  let weak = hash_password_with("x", n=16, r=1, p=1) catch { _ => fail("weak") }
  assert_true(needs_rehash(weak))
  let strong = hash_password_with(
    "x",
    n=default_scrypt_n,
    r=default_scrypt_r,
    p=default_scrypt_p,
  ) catch {
    _ => fail("strong")
  }
  assert_false(needs_rehash(strong))
}

///|
/// An empty or truncated digest must not authenticate anything.
///
/// The old `verify_password` derived exactly `expected.length()` bytes, so an
/// empty digest produced `scrypt(..., 0) == b""` and compared equal to `b""`.
/// A row provisioned without a password (SSO-only user, truncated import)
/// accepted any password.
test "empty and truncated digests are rejected" {
  for
    stored in [
      "$scrypt$n=16,r=1,p=1$c2FsdA$", "$scrypt$n=16,r=1,p=1$c2FsdA$YWJj", "$scrypt$n=16,r=1,p=1$$YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXoxMjM0NTY=",
    ] {
    let accepted = verify_password("anything", stored) catch { _ => false }
    assert_false(accepted, msg=stored)
  }
}

///|
/// A stored PHC string with an absurd N must be rejected by parameter bounds
/// before ROMix allocates anything.
test "oversized stored scrypt parameters are rejected without deriving" {
  let digest = @base64.encode(Bytes::make(32, b'\x00'), padding=false)
  let stored = "$scrypt$n=1073741824,r=1,p=1$c2FsdA$" + digest
  let rejected = try {
    ignore(verify_password("x", stored))
    false
  } catch {
    PasswordError::Scrypt(ScryptError::InvalidParameter(_)) => true
    _ => false
  }
  assert_true(rejected)
}
