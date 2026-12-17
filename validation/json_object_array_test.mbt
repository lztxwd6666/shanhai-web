///|
test "object array declarations share runtime checks and item schema" {
  let fields : Array[JsonField] = [
    { name: "book/title", kind: String, required: true, },
    { name: "edition", kind: Number, required: false, },
  ]
  let body : @json.Json = [
    { "book/title": "Aiko" },
    { "edition": "first" },
    null,
  ]
  assert_eq(
    validate_json_object_array(body, fields[:]).map(issue => {
      (issue.path, issue.code)
    }),
    [
      (["1", "book/title"], "missing"),
      (["1", "edition"], "type"),
      (["2"], "type"),
    ],
  )
  let expected : @json.Json = {
    "type": "array",
    "items": {
      "type": "object",
      "properties": {
        "book/title": { "type": "string" },
        "edition": { "type": "number" },
      },
      "required": ["book/title"],
    },
  }
  assert_eq(json_object_array_schema(fields[:]), expected)
}

///|
test "object array validation reports root kind once and accepts an empty array" {
  let fields : Array[JsonField] = [
    { name: "title", kind: String, required: true, },
  ]
  let object = @json.Json::empty_object()
  let empty : @json.Json = []
  assert_eq(validate_json_object_array(empty, fields[:]), [])
  assert_eq(validate_json_object_array(object, fields[:]), [
    json_type([], Some(object), expected=Array).unwrap(),
  ])
}
