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
  guard !title.trim().is_empty() else { raise BlankTitle }
  guard !version.trim().is_empty() else { raise BlankVersion }
  let paths = named_json_operation_paths(app, declarations)
  {
    "openapi": "3.0.3",
    "info": {
      "title": @json.Json::string(title),
      "version": @json.Json::string(version),
    },
    "paths": paths,
  }
}
