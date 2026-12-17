///|
/// A flat JSON object declaration with optional length rules on string fields.
pub struct JsonObjectContract {
  priv fields : Array[JsonField]
  priv lengths : Map[String, JsonStringLength]
}

///|
/// A string length was assigned to a missing or non-string property.
pub suberror JsonObjectContractError {
  NotStringProperty(String)
}

///|
/// Snapshot the fields and optional length assignments. Duplicate or null-only
/// fields are rejected by the shared schema rules. Length keys must name
/// declared string properties. No rules are inferred from a handler.
pub fn JsonObjectContract::new(
  fields : ArrayView[JsonField],
  lengths~ : Map[String, JsonStringLength] = Map([]),
) -> JsonObjectContract raise {
  ignore(json_object_schema(fields))
  for name, _ in lengths {
    guard fields.iter().any(field => field.name == name && field.kind is String) else {
      raise NotStringProperty(name)
    }
  }
  { fields: fields.to_owned(), lengths: lengths.copy(), }
}

///|
/// Validate a decoded object, preserving existing optional and required rules.
pub fn JsonObjectContract::validate(
  self : JsonObjectContract,
  body : @json.Json,
) -> Array[Violation] {
  validate_json_object_fields(body, self.fields[:], (field, value) => {
    match self.lengths.get(field.name) {
      Some(bounds) => bounds.validate([field.name], value)
      None => json_type([field.name], Some(value), expected=field.kind)
    }
  })
}

///|
/// Render a fresh schema fragment with the same declared length constraints.
pub fn JsonObjectContract::schema(
  self : JsonObjectContract,
) -> @json.Json raise JsonObjectSchemaError {
  render_json_object_schema(self.fields[:], field => {
    match self.lengths.get(field.name) {
      Some(bounds) => bounds.schema()
      None => json_schema_for_field(field)
    }
  })
}
