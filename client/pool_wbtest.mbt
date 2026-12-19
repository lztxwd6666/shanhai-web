///|
test "unknown verbs are not retried and dot segments collapse" {
  assert_false(is_idempotent("PROPFIND"))
  assert_eq(remove_dot_segments("/a/."), "/a/")
  assert_eq(remove_dot_segments("/a/.."), "/")
  assert_eq(remove_dot_segments("/a/./b/../c"), "/a/c")
  let base = { ..Url::parse("http://catalog.example/a/b"), path: "", }
  assert_eq(resolve_redirect(base, "../books"), "http://catalog.example/books")
}
