///|
/// Explicit path parameters and responses for a selected named dynamic GET.
pub(all) struct NamedDynamicGet {
  name : String
  parameters : Array[@validation.JsonField]
  responses : Array[ResponseDescription]
}

///|
/// Two selected templates have the same literal segments and capture slots.
pub suberror NamedMixedDocumentError {
  EquivalentDynamicPaths(String, String)
}

///|
/// Render selected static operations, JSON body contracts, and dynamic GETs
/// in one document. Dynamic GET metadata is limited to required string path
/// parameters and response descriptions. No metadata is inferred.
pub fn named_mixed_operation_document(
  app : @web.App,
  declarations : ArrayView[NamedDocumentEntry],
  contracts : ArrayView[NamedContractOperation],
  dynamic_gets : ArrayView[NamedDynamicGet],
  title~ : String,
  version~ : String,
) -> @json.Json raise {
  let document = named_operation_document_with_contracts(
    app,
    declarations,
    contracts,
    title~,
    version~,
  )
  let names : Set[String] = Set([])
  for declaration in declarations {
    names.insert(named_document_entry_name(declaration))
  }
  for contract in contracts {
    names.insert(contract.name)
  }
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) else {
    abort("named document must contain a Paths object")
  }
  let shapes : Map[String, String] = Map([])
  for declaration in dynamic_gets {
    let name = declaration.name
    guard !names.contains(name) else {
      raise NamedPathsError::DuplicateOperationId(name)
    }
    let fragment = named_dynamic_get_paths(
      app,
      name,
      declaration.parameters[:],
      declaration.responses[:],
    )
    guard fragment is @json.Object(entries) else {
      abort("named dynamic Paths fragment must be an object")
    }
    for path, item in entries {
      let shape = dynamic_template_shape(path)
      if shapes.get(shape) is Some(previous) {
        raise NamedMixedDocumentError::EquivalentDynamicPaths(previous, path)
      }
      shapes[shape] = path
      guard !paths.contains(path) else {
        raise NamedPathsError::DuplicatePathMethod(path~, verb="GET")
      }
      paths[path] = item
    }
    names.insert(name)
  }
  document
}

///|
fn dynamic_template_shape(path : String) -> String {
  let shape = StringBuilder()
  for segment in path.split("/") {
    if segment.has_prefix("{") && segment.has_suffix("}") {
      shape.write_string("{}")
    } else {
      shape.write_stringview(segment)
    }
    shape.write_char('/')
  }
  shape.to_string()
}
