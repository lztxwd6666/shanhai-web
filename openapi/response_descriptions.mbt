///|
/// A caller-declared description for an exact HTTP response status.
pub(all) struct ResponseDescription {
  status : Int32
  description : String
}

///|
/// A response set that cannot be represented as explicit status entries.
pub suberror ResponseDescriptionError {
  EmptyResponses
  InvalidStatus(Int32)
  DuplicateStatus(Int32)
  BlankDescription(Int32)
}

///|
/// Render an OpenAPI responses fragment containing descriptions by status.
///
/// Each exact status must be in 100..599, distinct, and carry a non-blank
/// description. Descriptions are preserved as supplied. This does not infer
/// responses from handlers or declare headers, media types or content schemas.
pub fn response_descriptions(
  responses : ArrayView[ResponseDescription],
) -> @json.Json raise ResponseDescriptionError {
  wrap_response_fields(response_description_fields(responses))
}

///|
fn response_description_fields(
  responses : ArrayView[ResponseDescription],
) -> Map[String, Map[String, @json.Json]] raise ResponseDescriptionError {
  guard responses.length() > 0 else { raise EmptyResponses }
  let out : Map[String, Map[String, @json.Json]] = Map([])
  for response in responses {
    let status = response.status
    guard status >= 100 && status <= 599 else { raise InvalidStatus(status) }
    let key = status.to_string()
    guard !out.contains(key) else { raise DuplicateStatus(status) }
    guard !response.description.trim().is_empty() else {
      raise BlankDescription(status)
    }
    out[key] = { "description": @json.Json::string(response.description) }
  }
  out
}

///|
fn wrap_response_fields(
  responses : Map[String, Map[String, @json.Json]],
) -> @json.Json {
  @json.Json::object(responses.map((_, fields) => @json.Json::object(fields)))
}
