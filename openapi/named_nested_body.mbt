///|
/// Describe one named JSON request body containing a declared nested object.
/// The same descriptor can be checked by validate_json_object_property.
/// Body presence is independent of the nested property's required flag.
/// This is a request fragment only; no route behavior is inferred or enforced.
///
/// This helper does not check the route method. Use this fragment for POST,
/// PUT, or PATCH; document GET with a response-only declaration.
pub fn named_json_object_property_fragment(
  app : @web.App,
  name : String,
  property : @validation.JsonObjectProperty,
  body_required~ : Bool,
) -> @json.Json raise {
  @json.Json::object(
    named_json_schema_fields(app, name, body_required, () => {
      @validation.json_object_property_schema(property)
    }),
  )
}
