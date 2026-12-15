///|
test "too many selected languages get a length error" {
  let choices = ["日本語", "Français", "English"]
  let path = ["languages"]
  assert_eq(array_length(path, choices, min=3, max=3), None)
  assert_eq(array_length(path, choices), None)
  assert_eq(array_length(path, choices, min=4).unwrap().args, { "min": 4 })
  let issue = array_length(path, choices, max=2).unwrap()
  assert_eq(
    errors_to_json([issue]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/languages\",\"code\":\"length\",\"args\":{\"max\":2}}]}",
  )
  assert_eq(choices, ["日本語", "Français", "English"])
}
