///|
/// The signed-cookie session and the server-side store must not share a cookie
/// name. They once both used `shanhai.sid`, and their values are mutually
/// invalid (the signed value contains '.', which `valid_session_id` rejects),
/// so mounting both made sessions fail at random: each wrote its own
/// Set-Cookie and the last one won.
test "the two session backends use different cookie names" {
  let signed = SessionConfig::new(secret=b"0123456789abcdef")
  let stored = SessionStoreConfig::default()
  assert_true(
    signed.name != stored.cookie,
    msg="session and session_store must not claim the same cookie",
  )
}

///|
/// And the default name of each is stable, so a deployment that already set a
/// cookie can keep reading it.
test "the default cookie names are stable" {
  let signed = SessionConfig::new(secret=b"0123456789abcdef")
  assert_eq(signed.name, "shanhai.sid")
  assert_eq(SessionStoreConfig::default().cookie, "shanhai.store")
}
