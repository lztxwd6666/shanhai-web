///|
/// One named property of a decoded JSON object.
#derive(Debug, Eq)
pub(all) struct JsonField {
  name : String
  kind : JsonKind
  required : Bool
}

///|
/// Check a decoded JSON object against explicit top-level properties.
///
/// Fields are checked in declaration order, including repeated descriptors.
/// Undeclared properties are allowed. A required property must be present;
/// explicit JSON null is present but only matches the Null kind. A non-object
/// yields a single root type violation.
pub fn validate_json_object(
  body : @json.Json,
  fields : ArrayView[JsonField],
) -> Array[Violation] {
  validate_json_object_fields(body, fields, (field, value) => {
    json_type([field.name], Some(value), expected=field.kind)
  })
}

///|
fn validate_json_object_fields(
  body : @json.Json,
  fields : ArrayView[JsonField],
  check_value : (JsonField, @json.Json) -> Violation?,
) -> Array[Violation] {
  guard body is @json.Object(properties) else {
    return match json_type([], Some(body), expected=JsonKind::Object) {
      Some(issue) => [issue]
      None => []
    }
  }
  let issues = []
  for field in fields {
    let issue = match properties.get(field.name) {
      Some(value) => check_value(field, value)
      None if field.required => required([field.name], (None : @json.Json?))
      None => None
    }
    if issue is Some(failure) {
      issues.push(failure)
    }
  }
  issues
}
