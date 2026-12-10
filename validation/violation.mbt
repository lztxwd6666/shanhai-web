///|
/// A machine-readable rejection of one field or the whole value.
///
/// `path` holds unescaped RFC 6901 token parts; `[]` is the root. The wire
/// format renders it as a JSON Pointer in `errors_to_json`.
#derive(Debug, Eq, @json.ToJson)
pub(all) struct Violation {
  path : Array[String]
  code : String
  args : Map[String, @json.Json]
}
