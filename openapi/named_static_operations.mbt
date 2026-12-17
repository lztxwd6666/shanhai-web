///|
/// An explicit static operation declaration. GET declares only response
/// descriptions; JSON bodies remain limited to POST, PUT and PATCH.
pub(all) enum NamedStaticOperation {
  Get(name~ : String, responses~ : Array[ResponseDescription])
  JsonBody(NamedJsonOperation)
}

///|
/// Assemble caller-selected named static operations. GET has no requestBody.
/// Responses are described, not inferred or enforced. Dynamic routes,
/// parameter documentation and response payloads are not inferred.
pub fn named_static_operation_paths(
  app : @web.App,
  declarations : ArrayView[NamedStaticOperation],
) -> @json.Json raise {
  assemble_named_paths(
    app,
    declarations,
    declaration => {
      match declaration {
        Get(name~, ..) => name
        JsonBody(entry) => entry.body.name
      }
    },
    declaration => {
      match declaration {
        Get(name~, responses~) =>
          @json.Json::object(named_get_fields(app, name, responses[:]))
        JsonBody(entry) => named_json_operation_fields(app, entry)
      }
    },
    get_only=declaration => declaration is Get(..),
  )
}

///|
fn named_get_fields(
  app : @web.App,
  name : String,
  responses : ArrayView[ResponseDescription],
) -> Map[String, @json.Json] raise {
  require_unique_named_route(app, name)
  {
    "operationId": @json.Json::string(name),
    "responses": response_descriptions(responses),
  }
}
