///|
test "named OpenAPI document encloses only explicit operations" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog")
  let declarations : Array[@openapi.NamedJsonOperation] = [
    {
      body: { name: "addItem", fields: [], body_required: true, },
      responses: [{ status: 201, description: "Created", }],
    },
  ]
  let paths = @openapi.named_json_operation_paths(app, declarations[:])
  let expected : @json.Json = {
    "openapi": "3.0.3",
    "info": { "title": "Catalog API", "version": "2026.1" },
    "paths": paths,
  }
  assert_eq(
    @openapi.named_json_operation_document(
      app,
      declarations[:],
      title="Catalog API",
      version="2026.1",
    ),
    expected,
  )
}

///|
test "named OpenAPI document requires explicit nonblank application info" {
  let app = @web.App::new()
  let title_error = try
    @openapi.named_json_operation_document(app, [], title=" ", version="1")
  catch {
    @openapi.NamedDocumentError::BlankTitle => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(title_error)
  let version_error = try
    @openapi.named_json_operation_document(app, [], title="Catalog", version="")
  catch {
    @openapi.NamedDocumentError::BlankVersion => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(version_error)
}
