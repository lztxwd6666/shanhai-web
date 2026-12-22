///|
/// One explicit response. None means description only; Some declares an
/// application/json object using these documented field declarations.
pub(all) struct JsonResponseDescription {
  response : ResponseDescription
  fields : Array[@validation.JsonField]?
}

///|
/// The declared response status cannot carry documented content.
pub suberror NamedJsonResponseError {
  NoContentStatus(Int32)
}

///|
/// Document object response shapes for one named static GET route.
/// Shapes reuse the shared JSON schema renderer but do not inspect handlers,
/// validate actual response bodies, or enforce declared statuses.
pub fn named_get_json_response_paths(
  app : @web.App,
  name : String,
  responses : ArrayView[JsonResponseDescription],
) -> @json.Json raise {
  assemble_named_paths(
    app,
    [name],
    value => value,
    route => {
      @json.Json::object(named_get_json_response_fields(app, route, responses))
    },
    get_only=_ => true,
  )
}

///|
fn named_get_json_response_fields(
  app : @web.App,
  route : String,
  responses : ArrayView[JsonResponseDescription],
) -> Map[String, @json.Json] raise {
  require_unique_named_route(app, route)
  let descriptions = responses.map(entry => entry.response)
  let entries = response_description_fields(descriptions[:])
  for entry in responses {
    if entry.fields is Some(fields) {
      let status = entry.response.status
      entries[status.to_string()]["content"] = json_response_content(
        status,
        fields[:],
      )
    }
  }
  {
    "operationId": @json.Json::string(route),
    "responses": wrap_response_fields(entries),
  }
}

///|
fn json_response_content(
  status : Int32,
  fields : ArrayView[@validation.JsonField],
) -> @json.Json raise {
  json_response_content_with(status, () => {
    @validation.json_object_schema(fields)
  })
}

///|
fn json_response_content_with(
  status : Int32,
  schema : () -> @json.Json raise,
) -> @json.Json raise {
  require_response_content_status(status)
  { "application/json": { "schema": schema() } }
}

///|
fn require_response_content_status(
  status : Int32,
) -> Unit raise NamedJsonResponseError {
  guard status >= 200 && status != 204 && status != 205 && status != 304 else {
    raise NamedJsonResponseError::NoContentStatus(status)
  }
}
