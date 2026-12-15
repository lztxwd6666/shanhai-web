///|
test "remove a repeated response field without changing the original response" {
  let cached = Response::text("report")
    .status(201)
    .header("X-Category", "draft")
    .header("x-category", "weekly")
    .header("X-Format", "summary")
  let delivered = cached.remove_header("X-CATEGORY")
  assert_eq(cached.inner().headers().get_all("x-category"), ["draft", "weekly"])
  assert_eq(delivered.inner().headers().get_all("x-category"), [])
  assert_eq(delivered.inner().headers().get("x-format"), Some("summary"))
  assert_eq(delivered.inner().body().bytes_of(), b"report")
  assert_eq(delivered.inner().status().code, 201)
}
