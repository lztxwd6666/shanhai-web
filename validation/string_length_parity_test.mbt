///|
test "string bounds agree with exact Unicode counts and preserve violations" {
  let bounds = [
    None,
    Some(-2147483648),
    Some(-1),
    Some(0),
    Some(1),
    Some(2),
    Some(3),
    Some(20),
    Some(2147483647),
  ]
  let endings = ["", "a", "東", "🚀", "e\u{301}", "東京🎨".repeat(256)]
  let path = ["profile", "display/name"]
  for head in endings {
    for end in endings {
      let value = head + end
      let exact = value.char_length()
      for min in bounds {
        for max in bounds {
          let current = string_length(path, value, min?, max?)
          let fails = (min is Some(lo) && exact < lo) ||
            (max is Some(hi) && exact > hi)
          if fails {
            let failure = current.unwrap()
            assert_eq(failure.path, path)
            assert_eq(failure.code, "length")
            let args : Map[String, @json.Json] = Map([])
            if min is Some(lo) {
              args["min"] = int64_arg(lo.to_int64())
            }
            if max is Some(hi) {
              args["max"] = int64_arg(hi.to_int64())
            }
            assert_eq(failure.args, args)
          } else {
            assert_eq(current, None)
          }
        }
      }
    }
  }
}

///|
test "fast length rejection keeps the existing envelope and path snapshot" {
  let path = ["profile", "display/name"]
  let failure = string_length(path, "東京🎨".repeat(256), min=2, max=20).unwrap()
  path.clear()
  assert_eq(
    errors_to_json([failure]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/profile/display~1name\",\"code\":\"length\",\"args\":{\"min\":2,\"max\":20}}]}",
  )
}
