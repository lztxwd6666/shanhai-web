///|
/// An explicit response schema cannot be added to the selected document.
pub suberror NamedMixedResponseError {
  UnknownResponseOperation(String)
  UnknownResponseStatus(operation~ : String, status~ : Int32)
  ResponseContentAlreadyDeclared(operation~ : String, status~ : Int32)
}

///|
fn[T] attach_mixed_response_content(
  paths : Map[String, @json.Json],
  declarations : Map[String, Map[Int32, T]],
  render : (T) -> @json.Json raise,
) -> Unit raise {
  attach_mixed_content(paths, declarations, (status, descriptor) => {
    json_response_content_with(status, () => render(descriptor))
  })
}

///|
fn[T] attach_mixed_content(
  paths : Map[String, @json.Json],
  declarations : Map[String, Map[Int32, T]],
  render : (Int32, T) -> @json.Json raise,
  merge_disjoint~ : Bool = false,
) -> Unit raise {
  guard !declarations.is_empty() else { return }
  let responses_by_operation : Map[String, Map[String, @json.Json]] = Map([])
  for _, path_item in paths {
    guard path_item is @json.Object(operations) else { continue }
    for _, operation in operations {
      if operation is @json.Object(fields) &&
        fields.get("operationId") is Some(@json.String(name)) &&
        fields.get("responses") is Some(@json.Object(responses)) {
        responses_by_operation[name] = responses
      }
    }
  }
  for operation, statuses in declarations {
    guard responses_by_operation.get(operation) is Some(responses) else {
      raise NamedMixedResponseError::UnknownResponseOperation(operation)
    }
    for status, descriptor in statuses {
      guard responses.get(status.to_string()) is Some(@json.Object(response)) else {
        raise NamedMixedResponseError::UnknownResponseStatus(
          operation~,
          status~,
        )
      }
      if response.get("content") is Some(existing) {
        guard merge_disjoint && existing is @json.Object(old) else {
          raise NamedMixedResponseError::ResponseContentAlreadyDeclared(
            operation~,
            status~,
          )
        }
        guard render(status, descriptor) is @json.Object(additional) else {
          raise NamedMixedResponseError::ResponseContentAlreadyDeclared(
            operation~,
            status~,
          )
        }
        let combined = old.copy()
        for media, schema in additional {
          guard !combined
            .keys()
            .any(previous => same_response_media(previous, media)) else {
            raise NamedMixedResponseError::ResponseContentAlreadyDeclared(
              operation~,
              status~,
            )
          }
          combined[media] = schema
        }
        response["content"] = @json.Json::object(combined)
      } else {
        response["content"] = render(status, descriptor)
      }
    }
  }
}

///|
/// Media type tokens are case-insensitive. Parameter text is left as declared
/// rather than folding potentially case-sensitive values or rewriting keys.
fn same_response_media(left : StringView, right : StringView) -> Bool {
  let left = left.trim()
  let right = right.trim()
  match (left.split_once(";"), right.split_once(";")) {
    (None, None) => @http.ascii_eq_ignore_case(left, right)
    (Some((lt, lp)), Some((rt, rp))) =>
      @http.ascii_eq_ignore_case(lt.trim(), rt.trim()) && lp.trim() == rp.trim()
    _ => false
  }
}
