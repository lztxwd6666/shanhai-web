///|
test "json object schema retains declared kinds and required order" {
  let fields : Array[JsonField] = [
    { name: "name/title", kind: String, required: true, },
    { name: "tags", kind: Array, required: false, },
    { name: "metadata", kind: Object, required: true, },
    { name: "cost", kind: Number, required: false, },
    { name: "active", kind: Boolean, required: false, },
  ]
  let schema : @json.Json = {
    "type": "object",
    "properties": {
      "name/title": { "type": "string" },
      "tags": { "type": "array", "items": {} },
      "metadata": { "type": "object" },
      "cost": { "type": "number" },
      "active": { "type": "boolean" },
    },
    "required": ["name/title", "metadata"],
  }
  assert_eq(json_object_schema(fields[:]), schema)
  let object : @json.Json = {
    "name/title": "Aiko",
    "metadata": {},
    "extra": true,
  }
  assert_eq(validate_json_object(object, fields[:]), [])
  let empty : @json.Json = { "type": "object", "properties": {} }
  let no_fields : Array[JsonField] = []
  assert_eq(json_object_schema(no_fields[:]), empty)
}

///|
test "json object schema rejects declarations it cannot represent" {
  let fields : Array[JsonField] = [
    { name: "state", kind: String, required: true, },
    { name: "state", kind: Boolean, required: false, },
    { name: "marker", kind: Null, required: true, },
  ]
  let duplicate = try json_object_schema(fields[:2]) catch {
    JsonObjectSchemaError::DuplicateProperty(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  let null_only = try json_object_schema(fields[2:]) catch {
    JsonObjectSchemaError::UnsupportedNullProperty(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(duplicate, Some("state"))
  assert_eq(null_only, Some("marker"))
}
