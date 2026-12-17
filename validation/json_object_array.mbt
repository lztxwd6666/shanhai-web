///|
/// Check a decoded array of objects using one shared field declaration.
/// The array may be empty. Each item is checked in order, with every issue
/// prefixed by its zero-based array index. A non-array reports one root issue.
pub fn validate_json_object_array(
  body : @json.Json,
  fields : ArrayView[JsonField],
) -> Array[Violation] {
  guard body is @json.Array(items) else {
    return match json_type([], Some(body), expected=JsonKind::Array) {
      Some(issue) => [issue]
      None => []
    }
  }
  let issues = []
  for i, item in items {
    for issue in validate_json_object(item, fields) {
      let path = [i.to_string()]
      path.append(issue.path[:])
      issues.push({ ..issue, path, })
    }
  }
  issues
}

///|
/// Render an array schema whose items use the same object field declarations
/// as validate_json_object_array. No array length or uniqueness is inferred.
pub fn json_object_array_schema(
  fields : ArrayView[JsonField],
) -> @json.Json raise JsonObjectSchemaError {
  { "type": "array", "items": json_object_schema(fields) }
}
