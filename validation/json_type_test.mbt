///|
test "a numeric name can be reported alongside a missing field" {
  let body : Map[String, @json.Json] = { "name": 27 }
  let errors = [
    required(["age"], body.get("age")),
    json_type(["name"], body.get("name"), expected=JsonKind::String),
  ].filter_map(error => error)
  assert_eq(
    errors_to_json(errors).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/age\",\"code\":\"missing\",\"args\":{}},{\"path\":\"/name\",\"code\":\"type\",\"args\":{\"expected\":\"string\",\"actual\":\"number\"}}]}",
  )
}

///|
test "type checking distinguishes omitted, null, and numeric text" {
  let path = ["nickname"]
  assert_eq(json_type(path, None, expected=JsonKind::String), None)
  assert_eq(required(path, Some(@json.null)), None)
  assert_eq(json_type(path, Some(@json.null), expected=JsonKind::Null), None)
  let issue = json_type(path, Some(@json.null), expected=JsonKind::String).unwrap()
  assert_eq(issue.args, { "expected": "string", "actual": "null" })
  let age = Some(@json.Json::string("35"))
  let issue = json_type(["age"], age, expected=JsonKind::Number).unwrap()
  assert_eq(issue.args, { "expected": "number", "actual": "string" })
}

///|
test "type checks accept the declared JSON kinds without truthiness checks" {
  for
    (value, expected) in [
      (@json.null, JsonKind::Null),
      (@json.Json::boolean(true), JsonKind::Boolean),
      (@json.Json::boolean(false), JsonKind::Boolean),
      (@json.Json::number(0.0), JsonKind::Number),
      (@json.Json::string("王"), JsonKind::String),
      (@json.Json::array([]), JsonKind::Array),
      (@json.Json::empty_object(), JsonKind::Object),
    ] {
    assert_eq(json_type([], Some(value), expected~), None)
  }
}
