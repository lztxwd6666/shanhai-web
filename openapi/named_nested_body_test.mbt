///|
test "named nested JSON body reflects the same literal schema used by validation" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog")
  let property : @validation.JsonObjectProperty = {
    name: "part/details",
    required: true,
    fields: [{ name: "edition", kind: Number, required: true, }],
  }
  let schema = @validation.json_object_property_schema(property)
  let expected : @json.Json = {
    "operationId": "addItem",
    "requestBody": {
      "required": false,
      "content": { "application/json": { "schema": schema } },
    },
  }
  assert_eq(
    @openapi.named_json_object_property_fragment(
      app,
      "addItem",
      property,
      body_required=false,
    ),
    expected,
  )
  let body : @json.Json = { "part/details": { "edition": 2 } }
  assert_eq(@validation.validate_json_object_property(body, property), [])
}

///|
test "named nested JSON fragment preserves binding and descriptor errors" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog")
  let property : @validation.JsonObjectProperty = {
    name: "details",
    required: true,
    fields: [
      { name: "edition", kind: Number, required: true, },
      { name: "edition", kind: String, required: false, },
    ],
  }
  let binding = try
    @openapi.named_json_object_property_fragment(
      app,
      "unknown",
      property,
      body_required=true,
    )
  catch {
    @openapi.NamedOperationError::UnknownRouteName(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(binding, Some("unknown"))
  let invalid = try
    @openapi.named_json_object_property_fragment(
      app,
      "addItem",
      property,
      body_required=true,
    )
  catch {
    @validation.JsonObjectSchemaError::DuplicateProperty(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(invalid, Some("edition"))
}
