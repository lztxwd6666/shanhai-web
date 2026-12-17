///|
/// Explicit JSON request-body and response declarations for one named route.
pub(all) struct NamedJsonOperation {
  body : NamedJsonBody
  responses : Array[ResponseDescription]
}

///|
/// Assemble named static POST, PUT and PATCH operations with explicit JSON
/// request bodies and nonempty response descriptions.
///
/// The caller selects which routes are documented. This emits a Paths Object,
/// not a full OpenAPI document, and does not infer response content or enforce
/// that handlers return the declared statuses.
pub fn named_json_operation_paths(
  app : @web.App,
  declarations : ArrayView[NamedJsonOperation],
) -> @json.Json raise {
  assemble_named_paths(app, declarations, d => d.body.name, declaration => {
    named_json_operation_fields(app, declaration)
  })
}

///|
fn named_json_operation_fields(
  app : @web.App,
  declaration : NamedJsonOperation,
) -> @json.Json raise {
  let body = declaration.body
  let operation = named_json_body_fields(
    app,
    body.name,
    body.fields[:],
    body.body_required,
  )
  operation["responses"] = response_descriptions(declaration.responses[:])
  @json.Json::object(operation)
}
