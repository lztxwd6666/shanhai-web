///|
/// Caller-declared media schemas for one selected named operation. Each media
/// type maps to an already-rendered OpenAPI Schema Object or Reference. The
/// request tuple carries its required flag; responses use exact status codes.
pub(all) struct NamedOperationMedia {
  request : (Map[String, @json.Json], Bool)?
  responses : Map[Int32, Map[String, @json.Json]]
}

///|
/// The media declaration has no content, a blank key, a non-object schema,
/// or an explicit request that would replace an existing object contract.
pub suberror NamedOperationMediaError {
  EmptyContent
  BlankMediaType
  InvalidSchema(String)
  RequestContentAlreadyDeclared(String)
}

///|
fn render_operation_media(
  schemas : Map[String, @json.Json],
) -> @json.Json raise NamedOperationMediaError {
  guard !schemas.is_empty() else { raise EmptyContent }
  let fields : Map[String, @json.Json] = Map([])
  for media, schema in schemas {
    guard !media.trim().is_empty() else { raise BlankMediaType }
    guard schema is @json.Object(_) else { raise InvalidSchema(media) }
    fields[media] = { "schema": schema }
  }
  @json.Json::object(fields)
}
