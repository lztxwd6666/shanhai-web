///|
/// Failure to identify one named route for explicit schema metadata.
#derive(Debug, Eq)
pub suberror NamedOperationError {
  UnknownRouteName(String)
  AmbiguousRouteName(String)
}

///|
/// Describe the explicitly declared JSON body for one named route.
///
/// The route name becomes operationId. The result is an operation fragment,
/// not a complete OpenAPI operation: it does not include responses or paths.
/// This does not infer or enforce handler behavior. Declaring the body itself
/// required is separate from requiring fields inside a present body.
///
/// This helper does not check the route method. Use this fragment for POST,
/// PUT, or PATCH; document GET with a response-only declaration.
pub fn named_json_body_fragment(
  app : @web.App,
  name : String,
  fields : ArrayView[@validation.JsonField],
  body_required~ : Bool,
) -> @json.Json raise {
  @json.Json::object(named_json_body_fields(app, name, fields, body_required))
}

///|
fn named_json_body_fields(
  app : @web.App,
  name : String,
  fields : ArrayView[@validation.JsonField],
  body_required : Bool,
) -> Map[String, @json.Json] raise {
  named_json_schema_fields(app, name, body_required, () => {
    @validation.json_object_schema(fields)
  })
}

///|
fn named_json_schema_fields(
  app : @web.App,
  name : String,
  body_required : Bool,
  render_schema : () -> @json.Json raise,
) -> Map[String, @json.Json] raise {
  named_body_content_fields(app, name, body_required, () => {
    "application/json": { "schema": render_schema() },
  })
}

///|
fn named_body_content_fields(
  app : @web.App,
  name : String,
  body_required : Bool,
  render_content : () -> @json.Json raise,
) -> Map[String, @json.Json] raise {
  require_unique_named_route(app, name)
  let content = render_content()
  {
    "operationId": @json.Json::string(name),
    "requestBody": {
      "required": @json.to_json(body_required),
      "content": content,
    },
  }
}

///|
fn require_unique_named_route(
  app : @web.App,
  name : String,
) -> Unit raise NamedOperationError {
  guard app.named_route(name) is Some(binding) else {
    raise UnknownRouteName(name)
  }
  let mut matches = 0
  for route in app.routes() {
    if route.verb == binding.verb && route.pattern == binding.pattern {
      matches += 1
      if matches > 1 {
        raise AmbiguousRouteName(name)
      }
    }
  }
}
