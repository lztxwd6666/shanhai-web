///|
test "disk validator metadata distinguishes same-second equal-size revisions" {
  let config = FilesConfig::new("unused")
  let seconds = 1709251200L
  let (first, first_date) = file_validators(
    config,
    18L,
    Some((seconds, 100000000)),
  )
  let (second, second_date) = file_validators(
    config,
    18L,
    Some((seconds, 200000000)),
  )
  assert_false(first == second)
  assert_true(first is Some(_))
  assert_true(second is Some(_))
  assert_eq(first_date, Some(seconds))
  assert_eq(second_date, first_date)
  assert_eq(
    second_date.map(@http.format_http_date),
    Some("Fri, 01 Mar 2024 00:00:00 GMT"),
  )
}

///|
test "disk validator metadata keeps size fallback and independent options" {
  let config = FilesConfig::new("unused")
  let mtime = Some((1709251200L, 200000000))
  let (tag, _) = file_validators(config, 18L, mtime)
  let (resized, _) = file_validators(config, 19L, mtime)
  assert_false(tag == resized)
  assert_eq(file_validators(config, 18L, None), (Some("\"18\""), None))
  assert_eq(
    file_validators({ ..config, etags: false, }, 18L, mtime),
    (None, Some(1709251200L)),
  )
  assert_eq(
    file_validators({ ..config, last_modified: false, }, 18L, mtime),
    (tag, None),
  )
}
