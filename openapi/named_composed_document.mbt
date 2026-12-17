///|
/// An explicit operation selected for a document. Existing static operation
/// descriptors can be reused; detailed GET adds declared query and response
/// shapes without a request body.
pub(all) enum NamedDocumentEntry {
  Static(NamedStaticOperation)
  GetWithMetadata(
    name~ : String,
    query~ : Array[@validation.JsonField],
    responses~ : Array[JsonResponseDescription],
  )
}

///|
/// Render a document containing selected static routes. Detailed GET
/// declarations share the existing string-query and JSON response rules.
/// No metadata is inferred, and handlers are neither invoked nor validated.
pub fn named_operation_document(
  app : @web.App,
  declarations : ArrayView[NamedDocumentEntry],
  title~ : String,
  version~ : String,
) -> @json.Json raise {
  named_document_envelope(title, version, () => {
    assemble_named_paths(
      app,
      declarations,
      named_document_entry_name,
      declaration => render_named_document_entry(app, declaration),
      get_only=named_document_entry_get_only,
    )
  })
}

///|
fn named_document_entry_name(declaration : NamedDocumentEntry) -> String {
  match declaration {
    Static(entry) => static_operation_name(entry)
    GetWithMetadata(name~, ..) => name
  }
}

///|
fn named_document_entry_get_only(declaration : NamedDocumentEntry) -> Bool {
  declaration is GetWithMetadata(..) || declaration is Static(Get(..))
}

///|
fn render_named_document_entry(
  app : @web.App,
  declaration : NamedDocumentEntry,
) -> @json.Json raise {
  match declaration {
    Static(entry) => render_static_operation(app, entry)
    GetWithMetadata(name~, query~, responses~) => {
      let operation = named_get_json_response_fields(app, name, responses[:])
      attach_query_parameters(operation, query[:])
      @json.Json::object(operation)
    }
  }
}
