///|
/// Explicit path parameters and responses for a selected named dynamic GET.
pub(all) struct NamedDynamicGet {
  name : String
  parameters : Array[@validation.JsonField]
  responses : Array[ResponseDescription]
}

///|
/// Explicit path parameters, JSON body contract and responses for a named PATCH.
pub(all) struct NamedDynamicPatch {
  name : String
  parameters : Array[@validation.JsonField]
  body : @validation.JsonObjectContract
  body_required : Bool
  responses : Array[ResponseDescription]
}

///|
/// Two selected templates have the same literal segments and capture slots.
pub suberror NamedMixedDocumentError {
  EquivalentDynamicPaths(String, String)
}

///|
/// Render selected static operations, JSON body contracts, and dynamic GETs
/// in one document. Optional dynamic PATCH entries add an explicit JSON body
/// contract. Both dynamic methods require explicit string captures and
/// response descriptions. Optional response fields add JSON object schemas
/// by selected operation ID and already-declared status. They cannot replace
/// content declared by detailed static GET metadata. Array responses use a
/// supplied object contract for each item and share the same status and
/// collision checks. Optional header fields add string header parameters by
/// selected operation ID. No metadata is inferred.
pub fn named_mixed_operation_document(
  app : @web.App,
  declarations : ArrayView[NamedDocumentEntry],
  contracts : ArrayView[NamedContractOperation],
  dynamic_gets : ArrayView[NamedDynamicGet],
  dynamic_patches~ : ArrayView[NamedDynamicPatch] = [],
  response_fields~ : Map[String, Map[Int32, Array[@validation.JsonField]]] = Map([],
  ),
  response_array_items~ : Map[
    String,
    Map[Int32, @validation.JsonObjectContract],
  ] = Map([]),
  header_fields~ : Map[String, Array[@validation.JsonField]] = Map([]),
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
    let (path, parameters) = named_dynamic_parameters(
      app,
      name,
      "GET",
      declaration.parameters[:],
    )
    let operation = named_get_fields(app, name, declaration.responses[:])
    operation["parameters"] = @json.Json::array(parameters)
    insert_dynamic_operation(
      paths,
      shapes,
      path,
      "get",
      @json.Json::object(operation),
    )
    names.insert(name)
  }
  for declaration in dynamic_patches {
    let name = declaration.name
    guard !names.contains(name) else {
      raise NamedPathsError::DuplicateOperationId(name)
    }
    let (path, parameters) = named_dynamic_parameters(
      app,
      name,
      "PATCH",
      declaration.parameters[:],
    )
    let operation = named_json_schema_fields(
      app,
      name,
      declaration.body_required,
      () => declaration.body.schema(),
    )
    operation["parameters"] = @json.Json::array(parameters)
    operation["responses"] = response_descriptions(declaration.responses[:])
    insert_dynamic_operation(
      paths,
      shapes,
      path,
      "patch",
      @json.Json::object(operation),
    )
    names.insert(name)
  }
  attach_mixed_response_content(paths, response_fields, fields => {
    @validation.json_object_schema(fields[:])
  })
  attach_mixed_response_content(paths, response_array_items, contract => {
    "type": "array",
    "items": contract.schema(),
  })
  attach_header_fields_to_paths(paths, header_fields)
  document
}

///|
fn insert_dynamic_operation(
  paths : Map[String, @json.Json],
  shapes : Map[String, String],
  path : String,
  verb : String,
  operation : @json.Json,
) -> Unit raise {
  let shape = dynamic_template_shape(path)
  if shapes.get(shape) is Some(previous) && previous != path {
    raise NamedMixedDocumentError::EquivalentDynamicPaths(previous, path)
  }
  let methods = match paths.get(path) {
    Some(@json.Object(item)) => {
      guard shapes.get(shape) is Some(_) && !item.contains(verb) else {
        raise NamedPathsError::DuplicatePathMethod(path~, verb=verb.to_upper())
      }
      item
    }
    Some(_) => abort("named Path Item must be an object")
    None => {
      let item : Map[String, @json.Json] = Map([])
      paths[path] = @json.Json::object(item)
      item
    }
  }
  methods[verb] = operation
  shapes[shape] = path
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
