///|
/// Authentication pinned to values computed by an independent implementation
/// (`hashlib`), so a change to the MoonBit SCRAM or MD5 path that still round
/// trips against itself cannot pass.

///|
test "md5 password matches the postgres formula" {
  // md5(md5("secretapp") + salt), salt = 01 02 03 04 05 06 07 08
  let salt = b"\x01\x02\x03\x04\x05\x06\x07\x08"
  assert_eq(
    md5_password("app", "secret", salt),
    "md50396a9ed83f1033e80a3b9cee55aba36",
  )
}

///|
test "scram client-final and server signature match the reference" {
  let first = scram_client_first("clientnonce", "app")
  assert_eq(first.message, "n,,n=,r=clientnonce")
  let raw = "r=clientnonceservernonce,s=AQIDBAUGBwgJCgsMDQ4PEA==,i=4096"
  let server_first = parse_scram_server_first(raw) catch { _ => fail("parse") }
  let finish = scram_client_final("secret", first, server_first)
  assert_eq(
    finish.message,
    "c=biws,r=clientnonceservernonce,p=jwVWkuBx04xEjHd7ibkQYPvzQYyM9ZlLex//KeD9NlU=",
  )
  assert_eq(
    finish.server_signature,
    "JbFQw0bLenEVP2IsYczAJfy/ak5oqDsL09b4WPDAyM8=",
  )
}

///|
test "scram server-first parses the postgres form" {
  let parsed = parse_scram_server_first(
    "r=clientnonceservernonce,s=AQIDBAUGBwgJCgsMDQ4PEA==,i=4096",
  ) catch {
    _ => fail("parse")
  }
  assert_eq(parsed.iterations, 4096)
  assert_eq(parsed.nonce, "clientnonceservernonce")
  assert_eq(parsed.salt.length(), 16)
}

///|
test "server-first with a padded salt parses" {
  let raw = "r=NlM-BnHGpQQJ1NxGXWqE3SblFr68HSI48anxulJOhsRoAOO5,s=MkB5OkWuh6oI2ZGu1vdenw==,i=4096"
  let parsed = parse_scram_server_first(raw) catch {
    PgError::Protocol(m) => fail("protocol: " + m)
    _ => fail("other")
  }
  assert_eq(parsed.iterations, 4096)
  assert_eq(parsed.salt.length(), 16)
}
