///|
/// A descriptor that cannot be represented by the shared schema subset.
#derive(Debug, Eq)
pub suberror JsonObjectSchemaError {
  DuplicateProperty(String)
  UnsupportedNullProperty(String)
}

///|
/// Render the common object/property subset of JSON Schema and OpenAPI 3.x.
/// This is a schema fragment, not a document or a route description.
///
/// Properties use their literal names. Required names retain declaration
/// order. Undeclared properties are allowed; nested objects and array items
/// are unconstrained. Null-only properties are rejected because OpenAPI 3.0
/// does not support the JSON Schema null type. Duplicate names are rejected
/// rather than losing a declaration.
pub fn json_object_schema(
  fields : ArrayView[JsonField],
) -> @json.Json raise JsonObjectSchemaError {
  render_json_object_schema(fields, json_schema_for_field)
}

///|
fn json_schema_for_field(
  field : JsonField,
) -> @json.Json raise JsonObjectSchemaError {
  match field.kind {
    Null => raise UnsupportedNullProperty(field.name)
    Array => { "type": "array", "items": {} }
    kind => { "type": @json.Json::string(kind.wire_name()) }
  }
}

///|
fn render_json_object_schema(
  fields : ArrayView[JsonField],
  field_schema : (JsonField) -> @json.Json raise JsonObjectSchemaError,
  closed~ : Bool = false,
) -> @json.Json raise JsonObjectSchemaError {
  let properties : Map[String, @json.Json] = Map([])
  let required : Array[@json.Json] = []
  for field in fields {
    guard !properties.contains(field.name) else {
      raise DuplicateProperty(field.name)
    }
    properties[field.name] = field_schema(field)
    if field.required {
      required.push(@json.Json::string(field.name))
    }
  }
  let schema : Map[String, @json.Json] = {
    "type": "object",
    "properties": @json.Json::object(properties),
  }
  if !required.is_empty() {
    schema["required"] = @json.Json::array(required)
  }
  if closed {
    schema["additionalProperties"] = @json.to_json(false)
  }
  @json.Json::object(schema)
}
