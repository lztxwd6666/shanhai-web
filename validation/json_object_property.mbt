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
  validate_named_json_property(body, property.name, property.required, value => {
    validate_json_object(value, property.fields[:])
  })
}

///|
fn validate_named_json_property(
  body : @json.Json,
  name : String,
  needed : Bool,
  check : (@json.Json) -> Array[Violation],
) -> Array[Violation] {
  guard body is @json.Object(root) else {
    return validate_json_object(body, [])
  }
  guard root.get(name) is Some(value) else {
    return if needed {
      match required([name], (None : @json.Json?)) {
        Some(issue) => [issue]
        None => []
      }
    } else {
      []
    }
  }
  check(value).map(fn(issue) {
    let path = [name]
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
  named_json_property_schema(
    property.name,
    property.required,
    json_object_schema(property.fields[:]),
  )
}

///|
fn named_json_property_schema(
  name : String,
  needed : Bool,
  child : @json.Json,
) -> @json.Json {
  let root : Map[String, @json.Json] = {
    "type": "object",
    "properties": @json.Json::object(Map([(name, child)])),
  }
  if needed {
    root["required"] = @json.Json::array([@json.Json::string(name)])
  }
  @json.Json::object(root)
}
