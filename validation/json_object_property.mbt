///|
/// One named object property and the field declarations checked within it.
/// The name is a literal JSON object key, not a pointer or dotted path.
pub(all) struct JsonObjectProperty {
  name : String
  required : Bool
  fields : Array[JsonField]
}

///|
/// Check one nested object property. Optional omission passes, while explicit
/// null is not an object. Child violations are prefixed by the property name.
/// A non-object root is reported once. Other root properties are not checked.
pub fn validate_json_object_property(
  body : @json.Json,
  property : JsonObjectProperty,
) -> Array[Violation] {
  guard body is @json.Object(root) else {
    return validate_json_object(body, [])
  }
  guard root.get(property.name) is Some(value) else {
    return if property.required {
      match required([property.name], (None : @json.Json?)) {
        Some(issue) => [issue]
        None => []
      }
    } else {
      []
    }
  }
  validate_json_object(value, property.fields[:]).map(fn(issue) {
    let path = [property.name]
    path.append(issue.path[:])
    { ..issue, path, }
  })
}

///|
/// Render a root object schema with the same nested property declaration.
/// Other root properties remain allowed. Child descriptors follow the
/// same schema compatibility rules as json_object_schema.
pub fn json_object_property_schema(
  property : JsonObjectProperty,
) -> @json.Json raise JsonObjectSchemaError {
  let child = json_object_schema(property.fields[:])
  let root : Map[String, @json.Json] = {
    "type": "object",
    "properties": @json.Json::object(Map([(property.name, child)])),
  }
  if property.required {
    root["required"] = @json.Json::array([@json.Json::string(property.name)])
  }
  @json.Json::object(root)
}
