///|
/// Missing application information required by a named-operation document.
pub suberror NamedDocumentError {
  BlankTitle
  BlankVersion
}

///|
/// Render an OpenAPI 3.0.3 document for an explicitly selected subset of
/// named static JSON operations. The application title and version are
/// required; the version is not the OpenAPI specification version.
///
/// Only the selected paths and their explicit request bodies and response
/// descriptions are emitted. Dynamic endpoints, servers, authentication,
/// and other behavior are not inferred.
pub fn named_json_operation_document(
  app : @web.App,
  declarations : ArrayView[NamedJsonOperation],
  title~ : String,
  version~ : String,
) -> @json.Json raise {
  named_document_envelope(title, version, () => {
    named_json_operation_paths(app, declarations)
  })
}

///|
/// Render a document for explicitly selected static GET and JSON-body routes.
/// GET has no request body. Responses and application info are supplied by
/// the caller; no handlers, dynamic paths, or runtime behavior are inferred.
pub fn named_static_operation_document(
  app : @web.App,
  declarations : ArrayView[NamedStaticOperation],
  title~ : String,
  version~ : String,
) -> @json.Json raise {
  named_document_envelope(title, version, () => {
    named_static_operation_paths(app, declarations)
  })
}

///|
fn named_document_envelope(
  title : String,
  version : String,
  render_paths : () -> @json.Json raise,
  schema_components~ : Map[String, @json.Json] = Map([]),
) -> @json.Json raise {
  guard !title.trim().is_empty() else { raise BlankTitle }
  guard !version.trim().is_empty() else { raise BlankVersion }
  let paths = render_paths()
  let document : Map[String, @json.Json] = {
    "openapi": "3.0.3",
    "info": {
      "title": @json.Json::string(title),
      "version": @json.Json::string(version),
    },
    "paths": paths,
  }
  if !schema_components.is_empty() {
    document["components"] = checked_schema_components(schema_components)
  }
  @json.Json::object(document)
}
