///|
/// The record is plain data: three fields, no text, comparable and
/// serializable as-is for logs and tests.
test "violation_is_a_plain_record" {
  let error = Violation::{
    path: ["user", "name"],
    code: "length",
    args: Map([("max", @json.Json::number(10.0))]),
  }
  assert_eq(error.path, ["user", "name"])
  assert_eq(error.code, "length")
  assert_eq(error.args.get("max"), Some(@json.Json::number(10.0)))
  assert_eq(error, Violation::{
    path: ["user", "name"],
    code: "length",
    args: Map([("max", @json.Json::number(10.0))]),
  })
  // The derived form is the debug shape, not the wire format: `path` stays an
  // array here and the envelope renders it as a JSON Pointer instead.
  assert_eq(
    @json.to_json(error).stringify(),
    "{\"path\":[\"user\",\"name\"],\"code\":\"length\",\"args\":{\"max\":10}}",
  )
}
