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

///|
test "remove a presentation field queued by set_cookie" {
  let original = Response::text("report").set_cookie("theme=dark")
  let changed = original.remove_header("sEt-CoOkIe")
  assert_eq(changed.cookies(), [])
  assert_eq(changed.inner().headers().get_all("set-cookie"), [])
  assert_eq(changed.inner().body().bytes_of(), b"report")
  assert_eq(original.cookies(), ["theme=dark"])
}

///|
test "replace all presentation field lines across raw and queued headers" {
  let original = Response::stream(length=12L, _ => ())
    .header("Set-Cookie", "theme=light")
    .set_cookie("layout=grid")
    .header("X-Format", "summary")
  let replaced = original.replace_header("SET-COOKIE", "theme=dark")
  assert_eq(replaced.inner().headers().get_all("set-cookie"), ["theme=dark"])
  assert_eq(replaced.cookies(), [])
  assert_eq(replaced.stream_length(), Some(12L))
  assert_true(replaced.is_streaming())
  assert_eq(replaced.inner().headers().get("X-Format"), Some("summary"))

  let removed = original.remove_header("Set-Cookie")
  assert_eq(removed.inner().headers().get_all("set-cookie"), [])
  assert_eq(removed.cookies(), [])
  assert_eq(removed.stream_length(), Some(12L))
  let unrelated = original
    .replace_header("X-Format", "detailed")
    .remove_header("X-Format")
  assert_eq(unrelated.cookies(), ["layout=grid"])
  assert_eq(unrelated.inner().headers().get_all("set-cookie"), ["theme=light"])
  assert_eq(original.cookies(), ["layout=grid"])
  assert_eq(original.inner().headers().get_all("set-cookie"), ["theme=light"])
}
