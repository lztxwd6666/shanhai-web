///|
test "absolute-form target yields the path" {
  let (path, query) = split_target("http://example.com/a/b?x=1")
  assert_eq(path, "/a/b")
  assert_eq(query, Some("x=1"))
}

///|
test "absolute-form with no path is /" {
  let (path, _) = split_target("http://example.com")
  assert_eq(path, "/")
}

///|
test "asterisk-form is the root" {
  let (path, _) = split_target("*")
  assert_eq(path, "/")
}

///|
test "origin-form is unchanged" {
  let (path, query) = split_target("/x/y?q=2")
  assert_eq(path, "/x/y")
  assert_eq(query, Some("q=2"))
}
