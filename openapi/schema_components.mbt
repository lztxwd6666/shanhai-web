///|
/// Invalid component metadata supplied to the canonical named document.
pub suberror NamedSchemaComponentError {
  InvalidComponentName(String)
  InvalidSchemaObject(String)
}

///|
fn component_name_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '.' ||
  c == '-' ||
  c == '_'
}

///|
fn checked_schema_components(
  schemas : Map[String, @json.Json],
) -> @json.Json raise NamedSchemaComponentError {
  let copied = Map([])
  for name, schema in schemas {
    guard !name.is_empty() && name.iter().all(component_name_char) else {
      raise InvalidComponentName(name)
    }
    guard schema is @json.Object(_) else { raise InvalidSchemaObject(name) }
    copied[name] = schema
  }
  { "schemas": @json.Json::object(copied) }
}
