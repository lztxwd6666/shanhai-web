///|
test "required checks field presence, not truthiness" {
  let body : Map[String, @json.Json] = {
    "nickname": @json.null,
    "count": 0,
    "active": false,
    "text": "",
  }
  for key in ["nickname", "count", "active", "text"] {
    assert_eq(required([key], body.get(key)), None)
  }
  let path = ["profile", "a~/b"]
  let failure = required(path, body.get("a~/b")).unwrap()
  path.clear()
  assert_eq(
    errors_to_json([failure]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/profile/a~0~1b\",\"code\":\"missing\",\"args\":{}}]}",
  )
}

///|
test "JSON string length counts code points, not UTF-16 units, bytes or graphemes" {
  assert_eq(string_length([], "山海🌊", min=3, max=3), None)
  assert_eq(string_length([], "", max=0), None)
  assert_eq(string_length([], "é", max=1), None)
  assert_eq(string_length([], "e\u{301}", max=1).unwrap().args, { "max": 1 })
  assert_eq(string_length([], "  ", min=2), None)
  assert_eq(string_length([], "😀", min=2).unwrap().args, { "min": 2 })
  let failure = string_length(["name"], "🌊山海", min=1, max=2).unwrap()
  assert_eq(failure.code, "length")
  assert_eq(failure.args, { "min": 1, "max": 2 })
}

///|
test "integer ranges are inclusive and large exact bounds survive serialization" {
  assert_eq(int_range(["age"], 0L, min=0L), None)
  assert_eq(int_range(["age"], 99L, max=99L), None)
  assert_eq(int_range(["age"], 42L), None)
  assert_eq(int_range([], -9223372036854775808L, max=0L), None)
  let low = int_range([], 9007199254740992L, min=9007199254740993L).unwrap()
  let high = int_range(["n"], 0L, max=-9223372036854775808L).unwrap()
  assert_eq(
    errors_to_json([low, high]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"\",\"code\":\"range\",\"args\":{\"min\":\"9007199254740993\"}},{\"path\":\"/n\",\"code\":\"range\",\"args\":{\"max\":\"-9223372036854775808\"}}]}",
  )
  let ordinary = int_range([], 6L, min=1L, max=5L).unwrap()
  assert_eq(ordinary.args, { "min": 1, "max": 5 })
}

///|
test "one_of is exact and preserves the allowed order without the rejected input" {
  let allowed = ["draft", "公开"]
  assert_eq(one_of([], "公开", allowed), None)
  let failed = one_of(["visibility"], "DRAFT", allowed).unwrap()
  allowed.clear()
  assert_eq(
    errors_to_json([failed]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/visibility\",\"code\":\"one_of\",\"args\":{\"allowed\":[\"draft\",\"公开\"]}}]}",
  )
  assert_true(one_of([], "draft", []) is Some(_))
}

///|
test "custom violation integer arguments use the same wire format as built-in bounds" {
  let min = int64_arg(10L)
  let max = int64_arg(9007199254740993L)
  let failure = Violation::{
    path: ["capacity", "used"],
    code: "cross_field",
    args: { "min": min, "max": max, "fields": ["limit"] },
  }
  assert_eq(
    errors_to_json([failure]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/capacity/used\",\"code\":\"cross_field\",\"args\":{\"min\":10,\"max\":\"9007199254740993\",\"fields\":[\"limit\"]}}]}",
  )
}

///|
test "integer arguments stay numbers through positive and negative 2^53" {
  for
    (value, expected) in [
      (0L, "0"),
      (9007199254740992L, "9007199254740992"),
      (-9007199254740992L, "-9007199254740992"),
      (9007199254740993L, "\"9007199254740993\""),
      (-9007199254740993L, "\"-9007199254740993\""),
      (9223372036854775807L, "\"9223372036854775807\""),
      (-9223372036854775808L, "\"-9223372036854775808\""),
    ] {
    assert_eq(int64_arg(value).stringify(), expected)
  }
}

///|
test "decimal form ratings must obey fractional inclusive bounds" {
  assert_eq(number_range(["rating"], 1.5, min=1.5, max=5.0), None)
  assert_eq(number_range(["rating"], 5.0, min=1.5, max=5.0), None)
  assert_eq(number_range(["rating"], 4.25, max=5.0), None)
  assert_eq(number_range(["rating"], 4.25), None)
  let low = number_range(["rating"], 1.25, min=1.5).unwrap()
  let high = number_range(["rating"], 5.25, min=1.5, max=5.0).unwrap()
  assert_eq(
    errors_to_json([low, high]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/rating\",\"code\":\"range\",\"args\":{\"min\":1.5}},{\"path\":\"/rating\",\"code\":\"range\",\"args\":{\"min\":1.5,\"max\":5}}]}",
  )
}

///|
test "a numeric rating must be finite even if no bounds are supplied" {
  let empty_average = 0.0 / 0.0
  let failure = number_range(["rating"], empty_average).unwrap()
  assert_eq(failure.code, "range")
  assert_true(failure.args.is_empty())
  assert_true(number_range(["rating"], 1.0 / 0.0, min=0.0) is Some(_))
  let bad_bounds = number_range(["rating"], 3.0, min=1.5, max=empty_average).unwrap()
  assert_eq(bad_bounds.args, { "min": 1.5 })
}
