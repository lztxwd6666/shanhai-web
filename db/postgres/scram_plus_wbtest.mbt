///|
test "SCRAM-PLUS transcript matches an independent synthetic binding vector" {
  let bare = "n=,r=clientnonce"
  let first : ScramFirst = { bare, message: scram_plus_header + bare, }
  let server = parse_scram_server_first(
    "r=clientnonceservernonce,s=AQIDBAUGBwgJCgsMDQ4PEA==,i=4096",
  )
  let binding = Bytes::from_array(FixedArray::makei(32, i => i.to_byte()))
  let finish = scram_plus_final("secret", first, server, binding)
  assert_eq(
    finish.message,
    "c=cD10bHMtc2VydmVyLWVuZC1wb2ludCwsAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=,r=clientnonceservernonce,p=pMnzFnm9vn1msf1hhGZf9BVqUx09llKxu1VYmUjnLt8=",
  )
  assert_eq(
    finish.server_signature,
    "0yq7JTHk0C2v0HTPvy+s/6um4VLL17n52OD0YyrPRr0=",
  )
}

///|
test "SCRAM-PLUS selection does not fall back to plain SCRAM" {
  assert_eq(
    scram_mechanism("SCRAM-SHA-256-PLUS\u0000SCRAM-SHA-256\u0000\u0000", true),
    "SCRAM-SHA-256-PLUS",
  )
  let denied = try {
    ignore(scram_mechanism("SCRAM-SHA-256\u0000\u0000", true))
    false
  } catch {
    PgError::Auth("scram_plus_required") => true
    e => raise e
  }
  assert_true(denied)
}
