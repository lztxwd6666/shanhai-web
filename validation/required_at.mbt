///|
/// Check that a value is present in decoded JSON using unescaped path tokens.
///
/// Object keys match exactly. Array indices are zero-based decimal tokens
/// without leading zeros. A missing key, an out-of-range index, or a value
/// that cannot be traversed produces the same `missing` violation as
/// `required`. The final value's type is not checked: JSON null is present.
/// An empty path refers to the whole value.
pub fn required_at(path : Array[String], body : @json.Json) -> Violation? {
  required(path, json_at(path, body))
}

///|
/// Resolve unescaped path tokens using the same lookup as `required_at`.
/// An unresolved path returns `None`; an explicit JSON null returns `Some(null)`.
/// An empty path returns the root. Objects and arrays are returned as-is, not copied.
pub fn json_at(path : Array[String], body : @json.Json) -> @json.Json? {
  let mut value = body
  for token in path {
    let child = match value {
      @json.Object(fields) => fields.get(token)
      @json.Array(items) =>
        array_index(token, items.length()).map(index => items[index])
      _ => None
    }
    guard child is Some(found) else { return None }
    value = found
  }
  Some(value)
}

///|
/// Read a JSON Pointer array index, stopping as soon as it is out of bounds.
fn array_index(token : StringView, length : Int32) -> Int32? {
  let width = token.length()
  guard width > 0 else { return None }
  guard width == 1 || token.code_unit_at(0) != 48 else { return None }
  let mut index = 0L
  for i in 0..<width {
    let code = token.code_unit_at(i)
    guard code >= 48 && code <= 57 else { return None }
    index = index * 10L + (code - 48).to_int().to_int64()
    guard index < length.to_int64() else { return None }
  }
  Some(index.to_int())
}
