///|
test "mixed operation document can be wrapped in a typed callable" {
  let render : (
    @web.App,
    ArrayView[@openapi.NamedDocumentEntry],
    ArrayView[@openapi.NamedContractOperation],
    ArrayView[@openapi.NamedDynamicGet],
    String,
    String,
  ) -> Json raise = (app, entries, contracts, gets, title, version) => {
    @openapi.named_mixed_operation_document(
      app,
      entries,
      contracts,
      gets,
      title~,
      version~,
    )
  }
  let document = render(@web.App::new(), [], [], [], "Catalog", "1")
  assert_eq(@validation.json_at(["openapi"], document), Some("3.0.3"))
}
