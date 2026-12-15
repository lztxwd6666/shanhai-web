///|
test "required presence follows array rows in a nested profile" {
  let body : @json.Json = {
    "profile": {
      "names": [
        { "given": "Élodie", "family": "王" },
        { "given": "Ana", "family": @json.null },
        { "given": "葵" },
      ],
    },
  }
  assert_eq(required_at(["profile", "names", "0", "family"], body), None)
  assert_eq(required_at(["profile", "names", "1", "family"], body), None)
  let path = ["profile", "names", "2", "family"]
  let failure = required_at(path, body).unwrap()
  path[2] = "1"
  assert_eq(
    errors_to_json([failure]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/profile/names/2/family\",\"code\":\"missing\",\"args\":{}}]}",
  )
  assert_true(required_at(["profile", "names", "3"], body) is Some(_))
}

///|
test "nested presence keeps object keys literal and the root present" {
  let body : @json.Json = {
    "display": { "姓/Family name": "王", "01": false, "nickname": "" },
  }
  assert_eq(required_at(["display", "姓/Family name"], body), None)
  assert_eq(required_at(["display", "01"], body), None)
  assert_eq(required_at(["display", "nickname"], body), None)
  assert_eq(required_at([], @json.null), None)
  assert_true(required_at(["display", "nickname", "given"], body) is Some(_))
}
