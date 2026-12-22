///|
/// An unsupported explicit header parameter declaration.
pub suberror NamedHeaderError {
  BlankParameterName
  DuplicateParameter(String)
  UnsupportedKind(String)
  InvalidName(String)
  ReservedName(String)
}

///|
/// Attach explicit header parameters to an operation object. Only string
/// header fields with RFC token names are accepted; duplicates are compared
/// ASCII case-insensitively, and Accept, Content-Type, and Authorization are
/// rejected because OpenAPI tooling ignores header parameters with those
/// names. Existing parameters (for example path captures) are preserved.
pub fn attach_header_parameters(
  operation : Map[String, @json.Json],
  fields : ArrayView[@validation.JsonField],
) -> Unit raise NamedHeaderError {
  attach_header_parameter_schemas(operation, fields, Map([]))
}

///|
fn attach_header_contract(
  operation : Map[String, @json.Json],
  declared : ArrayView[@validation.JsonField],
  contract : @validation.JsonObjectContract,
) -> Unit raise {
  let (fields, schemas) = string_parameter_contract(contract, declared, name => {
    raise NamedHeaderError::UnsupportedKind(name)
  })
  attach_header_parameter_schemas(operation, fields[:], schemas)
}

///|
fn attach_header_parameter_schemas(
  operation : Map[String, @json.Json],
  fields : ArrayView[@validation.JsonField],
  schemas : Map[String, @json.Json],
) -> Unit raise NamedHeaderError {
  let parameters = match operation.get("parameters") {
    Some(@json.Array(existing)) => existing.copy()
    _ => []
  }
  let seen : Array[String] = []
  for field in fields {
    let name = field.name
    guard !name.trim().is_empty() else { raise BlankParameterName }
    guard @http.is_token(name) else { raise InvalidName(name) }
    guard !is_reserved_header(name) else { raise ReservedName(name) }
    for previous in seen {
      guard !@http.ascii_eq_ignore_case(previous, name) else {
        raise DuplicateParameter(name)
      }
    }
    guard field.kind is @validation.JsonKind::String else {
      raise UnsupportedKind(name)
    }
    seen.push(name)
    let item : @json.Json = {
      "name": @json.Json::string(name),
      "in": "header",
      "required": @json.to_json(field.required),
      "schema": schemas.get(name).unwrap_or({ "type": "string" }),
    }
    parameters.push(item)
  }
  if !parameters.is_empty() {
    operation["parameters"] = @json.Json::array(parameters)
  }
}

///|
fn is_reserved_header(name : String) -> Bool {
  for reserved in ["accept", "content-type", "authorization"] {
    if @http.ascii_eq_ignore_case(name, reserved) {
      return true
    }
  }
  false
}

///|
fn attach_header_fields_to_paths(
  paths : Map[String, @json.Json],
  header_fields : Map[String, Array[@validation.JsonField]],
) -> Unit raise {
  let used : Set[String] = Set([])
  for _, item in paths {
    guard item is @json.Object(operations) else {
      abort("OpenAPI Path Item must be an object")
    }
    for _, operation in operations {
      guard operation is @json.Object(fields) else {
        abort("OpenAPI operation must be an object")
      }
      guard fields.get("operationId") is Some(@json.String(name)) else {
        continue
      }
      if header_fields.get(name) is Some(declared) {
        attach_header_parameters(fields, declared[:])
        used.insert(name)
      }
    }
  }
  for name, _ in header_fields {
    guard used.contains(name) else {
      raise NamedOperationError::UnknownRouteName(name)
    }
  }
}
