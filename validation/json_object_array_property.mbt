///|
/// A literal object key whose value is an array of declared object items.
pub(all) struct JsonObjectArrayProperty {
  name : String
  required : Bool
  fields : Array[JsonField]
}

///|
/// Check one nested array of objects. Paths are prefixed with the property
/// name and then the zero-based item index. Optional omission and empty arrays
/// pass; explicit null fails. Other root properties are not checked.
pub fn validate_json_object_array_property(
  body : @json.Json,
  property : JsonObjectArrayProperty,
) -> Array[Violation] {
  validate_named_json_property(body, property.name, property.required, value => {
    validate_json_object_array(value, property.fields[:])
  })
}

///|
/// Render the corresponding root object schema, allowing other properties.
/// The item schema uses the same fields as the array property validator.
pub fn json_object_array_property_schema(
  property : JsonObjectArrayProperty,
) -> @json.Json raise JsonObjectSchemaError {
  named_json_property_schema(
    property.name,
    property.required,
    json_object_array_schema(property.fields[:]),
  )
}
