///|
test "trailing slash location accepts ordinary relative URI references only" {
  assert_true(valid_trailing_slash_location("/notes/?tag=book%20club&sort=a"))
  assert_true(valid_trailing_slash_location("/about?"))
  assert_true(valid_trailing_slash_location("/notes/?next=/archive?view=short"))
  assert_false(valid_trailing_slash_location("notes/"))
  assert_false(valid_trailing_slash_location("/notes/?tag=book club"))
  assert_false(valid_trailing_slash_location("/notes/?progress=100%"))
}
