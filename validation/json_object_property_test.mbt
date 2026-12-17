///|
test "nested object property shares literal names and requirements across schema and validation" {
  let property : JsonObjectProperty = {
    name: "meta/data",
    required: true,
    fields: [{ name: "edition~code", kind: Number, required: true, }],
  }
  let wrong : @json.Json = { "meta/data": { "edition~code": "first" } }
  assert_eq(
    validate_json_object_property(wrong, property).map(issue => {
      (issue.path, issue.code)
    }),
    [(["meta/data", "edition~code"], "type")],
  )
  let expected : @json.Json = {
    "type": "object",
    "properties": {
      "meta/data": {
        "type": "object",
        "properties": { "edition~code": { "type": "number" } },
        "required": ["edition~code"],
      },
    },
    "required": ["meta/data"],
  }
  assert_eq(json_object_property_schema(property), expected)
}

///|
test "nested object property distinguishes omission null and invalid root" {
  let property : JsonObjectProperty = {
    name: "meta",
    required: false,
    fields: [],
  }
  let absent = @json.Json::empty_object()
  let null_child : @json.Json = { "meta": null }
  let null_root = @json.null
  assert_eq(validate_json_object_property(absent, property), [])
  assert_eq(
    validate_json_object_property(absent, { ..property, required: true, }).map(issue => {
      issue.code
    }),
    ["missing"],
  )
  assert_eq(
    validate_json_object_property(null_child, property).map(issue => issue.path),
    [["meta"]],
  )
  assert_eq(
    validate_json_object_property(null_root, property).map(issue => issue.path),
    [[]],
  )
  let schema = json_object_property_schema(property)
  assert_eq(json_at(["required"], schema), None)
}
