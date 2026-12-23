///|
/// An unsupported explicit query parameter declaration.
pub suberror NamedQueryError {
  BlankParameterName
  DuplicateParameter(String)
  UnsupportedKind(String)
}

///|
/// Document query parameters for one selected named static GET route.
///
/// Only literal nonblank, distinct string keys are supported. The same
/// JsonField descriptor can check a JSON object the application has built
/// from query values. The function does not read a request, coerce values,
/// define how repeated query values are interpreted, or enforce validation.
/// Response descriptions remain explicit; GET has no request body.
pub fn named_get_query_paths(
  app : @web.App,
  name : String,
  fields : ArrayView[@validation.JsonField],
  responses : ArrayView[ResponseDescription],
) -> @json.Json raise {
  assemble_named_paths(
    app,
    [name],
    value => value,
    route => {
      let operation = named_get_fields(app, route, responses)
      attach_query_parameters(operation, fields)
      @json.Json::object(operation)
    },
    get_only=_ => true,
  )
}

///|
fn attach_query_parameters(
  operation : Map[String, @json.Json],
  fields : ArrayView[@validation.JsonField],
  allow_explicit_boolean~ : Bool = false,
  schemas~ : Map[String, @json.Json] = Map([]),
) -> Unit raise NamedQueryError {
  let parameters = match operation.get("parameters") {
    Some(@json.Array(existing)) => existing.copy()
    _ => []
  }
  let names : Set[String] = Set([])
  for field in fields {
    guard !field.name.trim().is_empty() else { raise BlankParameterName }
    guard !names.contains(field.name) else {
      raise DuplicateParameter(field.name)
    }
    let contract_schema = schemas.get(field.name)
    let boolean = allow_explicit_boolean &&
      field.kind is @validation.JsonKind::Boolean &&
      contract_schema is None
    let schema = contract_schema.unwrap_or(
      if boolean {
        { "type": "boolean" }
      } else {
        { "type": "string" }
      },
    )
    let repeated = field.kind is @validation.JsonKind::Array &&
      is_string_array_parameter(schema)
    guard field.kind is @validation.JsonKind::String || boolean || repeated else {
      raise UnsupportedKind(field.name)
    }
    names.insert(field.name)
    let item : Map[String, @json.Json] = {
      "name": @json.Json::string(field.name),
      "in": "query",
      "required": @json.to_json(field.required),
      "schema": schema,
    }
    if repeated {
      item["style"] = @json.Json::string("form")
      item["explode"] = @json.to_json(true)
    }
    parameters.push(@json.Json::object(item))
  }
  if !parameters.is_empty() {
    operation["parameters"] = @json.Json::array(parameters)
  }
}

///|
fn attach_query_contract(
  operation : Map[String, @json.Json],
  declared : ArrayView[@validation.JsonField],
  contract : @validation.JsonObjectContract,
) -> Unit raise {
  let (fields, properties) = string_parameter_contract(
    contract,
    declared,
    name => raise NamedQueryError::UnsupportedKind(name),
    allow_query_arrays=true,
  )
  attach_query_parameters(
    operation,
    fields[:],
    schemas=properties,
    allow_explicit_boolean=true,
  )
}

///|
fn string_parameter_contract(
  contract : @validation.JsonObjectContract,
  declared : ArrayView[@validation.JsonField],
  unsupported : (String) -> Unit raise,
  allow_query_arrays~ : Bool = false,
) -> (Array[@validation.JsonField], Map[String, @json.Json]) raise {
  guard contract.schema() is @json.Object(schema) &&
    schema.get("properties") is Some(@json.Object(properties)) else {
    abort("JSON object contract must render properties")
  }
  let required : Set[String] = Set([])
  if schema.get("required") is Some(@json.Array(items)) {
    for item in items {
      if item is @json.String(name) {
        required.insert(name)
      }
    }
  }
  let fields = declared.to_owned()
  for name, property in properties {
    let kind : @validation.JsonKind = if property is @json.Object(shape) &&
      shape.get("type") is Some(@json.String("string")) &&
      !(shape.get("nullable") is Some(@json.True)) {
      String
    } else if allow_query_arrays && is_string_array_parameter(property) {
      Array
    } else {
      unsupported(name)
      String
    }
    fields.push({ name, kind, required: required.contains(name), })
  }
  (fields, properties)
}

///|
fn is_string_array_parameter(schema : @json.Json) -> Bool {
  schema is @json.Object(shape) &&
  shape.get("type") is Some(@json.String("array")) &&
  shape.get("items") is Some(@json.Object(items)) &&
  items.get("type") is Some(@json.String("string"))
}
