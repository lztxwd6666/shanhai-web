///|
test "nested object array shares property and item shape across schema and validation" {
  let property : JsonObjectArrayProperty = {
    name: "catalog/items",
    required: true,
    fields: [{ name: "title~name", kind: String, required: true, }],
  }
  let body : @json.Json = {
    "catalog/items": [{ "title~name": "Trees" }, { "title~name": 2 }, null],
  }
  assert_eq(
    validate_json_object_array_property(body, property).map(issue => {
      (issue.path, issue.code)
    }),
    [
      (["catalog/items", "1", "title~name"], "type"),
      (["catalog/items", "2"], "type"),
    ],
  )
  let item_array = json_object_array_schema(property.fields[:])
  let expected : @json.Json = {
    "type": "object",
    "properties": { "catalog/items": item_array },
    "required": ["catalog/items"],
  }
  assert_eq(json_object_array_property_schema(property), expected)
}

///|
test "nested object array distinguishes missing null and empty values" {
  let property : JsonObjectArrayProperty = {
    name: "items",
    required: false,
    fields: [],
  }
  let missing = @json.Json::empty_object()
  let wrong : @json.Json = { "items": null }
  let empty : @json.Json = { "items": [], "unrelated": true }
  assert_eq(validate_json_object_array_property(missing, property), [])
  assert_eq(validate_json_object_array_property(empty, property), [])
  assert_eq(
    validate_json_object_array_property(wrong, property).map(issue => {
      (issue.path, issue.code)
    }),
    [(["items"], "type")],
  )
  let needed = { ..property, required: true, }
  assert_eq(
    validate_json_object_array_property(missing, needed).map(issue => {
      (issue.path, issue.code)
    }),
    [(["items"], "missing")],
  )
  assert_eq(
    json_at(["required"], json_object_array_property_schema(property)),
    None,
  )
}
