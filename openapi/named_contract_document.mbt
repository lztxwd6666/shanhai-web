///|
/// Explicit JSON body contract and response descriptions for one named route.
pub(all) struct NamedContractOperation {
  name : String
  body : @validation.JsonObjectContract
  body_required : Bool
  responses : Array[ResponseDescription]
}

///|
priv enum ContractDocumentEntry {
  Existing(NamedDocumentEntry)
  Contract(NamedContractOperation)
}

///|
/// Render a static document with existing entries and selected POST, PUT, or
/// PATCH operations whose bodies use shared object contracts. Existing entries
/// are emitted first. All entries use the same route and collision checks.
///
/// Handlers may explicitly validate decoded JSON with the same contract.
/// The document builder does not read a request, install validation, or
/// infer response semantics.
pub fn named_operation_document_with_contracts(
  app : @web.App,
  declarations : ArrayView[NamedDocumentEntry],
  contracts : ArrayView[NamedContractOperation],
  title~ : String,
  version~ : String,
) -> @json.Json raise {
  named_document_envelope(title, version, () => {
    let entries : Array[ContractDocumentEntry] = declarations.map(entry => {
      Existing(entry)
    })
    for entry in contracts {
      entries.push(Contract(entry))
    }
    assemble_named_paths(
      app,
      entries[:],
      entry => {
        match entry {
          Existing(declaration) => named_document_entry_name(declaration)
          Contract(declaration) => declaration.name
        }
      },
      entry => {
        match entry {
          Existing(declaration) => render_named_document_entry(app, declaration)
          Contract(declaration) => {
            let operation = named_json_schema_fields(
              app,
              declaration.name,
              declaration.body_required,
              () => declaration.body.schema(),
            )
            operation["responses"] = response_descriptions(
              declaration.responses[:],
            )
            @json.Json::object(operation)
          }
        }
      },
      get_only=entry => {
        match entry {
          Existing(declaration) => named_document_entry_get_only(declaration)
          Contract(_) => false
        }
      },
    )
  })
}
