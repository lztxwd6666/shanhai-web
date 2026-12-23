///|
/// An explicit response link to another selected local operation.
/// This subset does not supply runtime expressions or follow the link.
pub(all) struct NamedResponseLink {
  operation_id : String
  description : String?
}

///|
/// A response link must have a name and resolve to a selected operation.
pub suberror NamedResponseLinkError {
  BlankName
  UnknownTarget(String)
}

///|
fn attach_named_response_links(
  name : String,
  operation : Map[String, @json.Json],
  links : Map[Int32, Map[String, NamedResponseLink]],
) -> Unit raise {
  guard operation.get("responses") is Some(@json.Object(responses)) else {
    raise NamedMixedResponseError::UnknownResponseOperation(name)
  }
  for status, declarations in links {
    guard responses.get(status.to_string()) is Some(@json.Object(response)) else {
      raise NamedMixedResponseError::UnknownResponseStatus(
        operation=name,
        status~,
      )
    }
    let rendered = Map([])
    for label, link in declarations {
      guard !label.trim().is_empty() else { raise BlankName }
      let item = Map([("operationId", @json.Json::string(link.operation_id))])
      if link.description is Some(description) {
        item["description"] = @json.Json::string(description)
      }
      rendered[label] = @json.Json::object(item)
    }
    if !rendered.is_empty() {
      response["links"] = @json.Json::object(rendered)
    }
  }
}

///|
fn validate_named_response_links(
  selected : Set[String],
  declarations : Map[String, Map[Int32, Map[String, NamedResponseLink]]],
) -> Unit raise {
  for name, statuses in declarations {
    guard selected.contains(name) else {
      raise NamedMixedResponseError::UnknownResponseOperation(name)
    }
    for _, links in statuses {
      for _, link in links {
        guard selected.contains(link.operation_id) else {
          raise NamedResponseLinkError::UnknownTarget(link.operation_id)
        }
      }
    }
  }
}
