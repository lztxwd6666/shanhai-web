///|
/// Two middlewares that each set `Vary` must produce one merged field, not two.
/// compress adds Accept-Encoding and CORS adds Origin; before this, a response
/// that passed through both carried two `Vary` fields.
async test "vary merges into one field" {
  let base = Response::text("x").vary("Accept-Encoding").vary("Origin")
  let all = base.inner().headers().get_all("Vary")
  assert_eq(all.length(), 1)
  assert_eq(all[0], "Accept-Encoding, Origin")
}

///|
/// Adding a dimension that is already listed is a no-op.
async test "vary is idempotent" {
  let once = Response::text("x").vary("Origin")
  let twice = once.vary("Origin")
  let all = twice.inner().headers().get_all("Vary")
  assert_eq(all.length(), 1)
  assert_eq(all[0], "Origin")
}

///|
/// Adding a value already present in a comma list does not duplicate it.
async test "vary detects an existing dimension in a list" {
  let listed = Response::text("x").vary("Origin, Accept-Encoding")
  let same = listed.vary("Accept-Encoding")
  assert_eq(
    same.inner().headers().get_all("Vary")[0],
    "Origin, Accept-Encoding",
  )
}
