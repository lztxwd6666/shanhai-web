///|
fn describe_mixed_document_error(
  error : @openapi.NamedMixedDocumentError,
) -> String {
  match error {
    @openapi.NamedMixedDocumentError::EquivalentDynamicPaths(first, second) =>
      first + " conflicts with " + second
  }
}

///|
test "existing consumers can exhaustively match mixed path errors" {
  ignore(describe_mixed_document_error)
}
