///|
/// An explicit response header declaration has an unsupported name or shape.
pub suberror NamedResponseHeaderError {
  InvalidName(String)
  DuplicateName(String)
  InvalidHeaderObject(String)
}

///|
fn attach_named_response_headers(
  name : String,
  operation : Map[String, @json.Json],
  headers : Map[Int32, Map[String, @json.Json]],
) -> Unit raise {
  guard operation.get("responses") is Some(@json.Object(responses)) else {
    raise NamedMixedResponseError::UnknownResponseOperation(name)
  }
  for status, fields in headers {
    guard responses.get(status.to_string()) is Some(@json.Object(response)) else {
      raise NamedMixedResponseError::UnknownResponseStatus(
        operation=name,
        status~,
      )
    }
    let seen : Array[String] = []
    for header, definition in fields {
      guard @http.is_token(header) &&
        !@http.ascii_eq_ignore_case(header, "content-type") else {
        raise NamedResponseHeaderError::InvalidName(header)
      }
      for previous in seen {
        guard !@http.ascii_eq_ignore_case(previous, header) else {
          raise NamedResponseHeaderError::DuplicateName(header)
        }
      }
      guard definition is @json.Object(_) else {
        raise NamedResponseHeaderError::InvalidHeaderObject(header)
      }
      seen.push(header)
    }
    if !fields.is_empty() {
      response["headers"] = @json.Json::object(fields.copy())
    }
  }
}
