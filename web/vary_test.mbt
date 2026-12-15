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

///|
test "vary coalesces repeated fields without discarding an earlier key" {
  let original = Response::text("hello")
    .header("Vary", "Origin, Accept-Language")
    .header("vary", "X-Tenant, ORIGIN")
    .set_cookie("lang=en")
  let merged = original.vary("accept-language, Accept-Encoding")
  assert_eq(merged.inner().headers().get_all("Vary"), [
    "Origin, Accept-Language, X-Tenant, Accept-Encoding",
  ])
  assert_eq(original.inner().headers().get_all("Vary").length(), 2)
  assert_eq(merged.inner().body().bytes_of(), b"hello")
  assert_eq(merged.cookies(), ["lang=en"])
}

///|
test "vary wildcard subsumes named fields in either order" {
  for
    response in [
      Response::text("x").header("Vary", "*").vary("Origin"),
      Response::text("x").vary("Origin").vary("*"),
      Response::text("x")
      .header("Vary", "Origin")
      .header("vary", "*")
      .vary("Origin"),
    ] {
    assert_eq(response.inner().headers().get_all("Vary"), ["*"])
  }
}

///|
test "vary retains a sized stream and ignores empty dimensions" {
  let response = Response::stream(_ => (), length=42L)
    .header("Vary", "Origin")
    .header("Vary", ", Accept-Language")
    .vary(", accept-encoding, ")
  assert_true(response.is_streaming())
  assert_eq(response.stream_length(), Some(42L))
  assert_eq(response.inner().headers().get_all("Vary"), [
    "Origin, Accept-Language, accept-encoding",
  ])
  assert_eq(Response::new(200).vary("").inner().headers().get("vary"), None)
}
