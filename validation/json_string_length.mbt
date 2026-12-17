///|
/// Inclusive Unicode code-point bounds for a JSON string.
pub struct JsonStringLength {
  priv min : Int32?
  priv max : Int32?
}

///|
/// Bounds that cannot describe a shared validation and schema contract.
pub suberror JsonStringLengthError {
  NegativeBound(Int32)
  InvertedBounds(min~ : Int32, max~ : Int32)
}

///|
/// Check the declaration once before using it for validation or schema.
pub fn JsonStringLength::new(
  min? : Int32,
  max? : Int32,
) -> JsonStringLength raise JsonStringLengthError {
  if min is Some(bound) && bound < 0 {
    raise NegativeBound(bound)
  }
  if max is Some(bound) && bound < 0 {
    raise NegativeBound(bound)
  }
  if min is Some(lo) && max is Some(hi) && lo > hi {
    raise InvertedBounds(min=lo, max=hi)
  }
  { min, max, }
}

///|
/// Check a present decoded JSON value without coercion or normalization.
/// Non-strings produce the existing type violation; strings use string_length.
pub fn JsonStringLength::validate(
  self : JsonStringLength,
  path : Array[String],
  value : @json.Json,
) -> Violation? {
  match value {
    @json.String(text) =>
      string_length(path, text, min?=self.min, max?=self.max)
    _ => json_type(path, Some(value), expected=String)
  }
}

///|
/// Render a string schema fragment using the same bounds as validate.
/// This does not bind the declaration to a handler or validate a request.
pub fn JsonStringLength::schema(self : JsonStringLength) -> @json.Json {
  let result : Map[String, @json.Json] = { "type": "string" }
  if self.min is Some(bound) {
    result["minLength"] = int64_arg(bound.to_int64())
  }
  if self.max is Some(bound) {
    result["maxLength"] = int64_arg(bound.to_int64())
  }
  @json.Json::object(result)
}
