///|
/// The six JSON value kinds. JSON booleans include both true and false.
#derive(Eq, Debug)
pub(all) enum JsonKind {
  Null
  Boolean
  Number
  String
  Array
  Object
}

///|
/// Check the kind of a present JSON field without coercion.
///
/// A missing field is skipped; pair this with `required` if omission is an
/// error. An explicit JSON null has kind `JsonKind::Null`. A mismatch returns
/// the `type` code with `expected` and `actual` kind names, not the input value.
pub fn json_type(
  path : Array[String],
  value : @json.Json?,
  expected~ : JsonKind,
) -> Violation? {
  guard value is Some(present) else { return None }
  let actual = json_kind(present)
  if actual == expected {
    return None
  }
  Some({
    path: path.copy(),
    code: "type",
    args: {
      "expected": @json.Json::string(expected.wire_name()),
      "actual": @json.Json::string(actual.wire_name()),
    },
  })
}

///|
fn json_kind(value : @json.Json) -> JsonKind {
  match value {
    @json.Null => JsonKind::Null
    @json.True | @json.False => JsonKind::Boolean
    @json.Number(_, ..) => JsonKind::Number
    @json.String(_) => JsonKind::String
    @json.Array(_) => JsonKind::Array
    @json.Object(_) => JsonKind::Object
  }
}

///|
fn JsonKind::wire_name(self : JsonKind) -> String {
  match self {
    Null => "null"
    Boolean => "boolean"
    Number => "number"
    String => "string"
    Array => "array"
    Object => "object"
  }
}
