///|
test "a static document groups explicit GET and JSON POST without inventing metadata" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("readCatalog", @http.Get, "/catalog")
    .name_route("addItem", @http.Post, "/catalog")
  let post : @openapi.NamedJsonOperation = {
    body: { name: "addItem", fields: [], body_required: true, },
    responses: [{ status: 201, description: "Created", }],
  }
  let json_only = @openapi.named_json_operation_document(
    app,
    [post],
    title="Catalog API",
    version="1",
  )
  assert_eq(
    @openapi.named_static_operation_document(
      app,
      [JsonBody(post)],
      title="Catalog API",
      version="1",
    ),
    json_only,
  )
  let mixed = @openapi.named_static_operation_document(
    app,
    [
      Get(name="readCatalog", responses=[
        { status: 200, description: "Catalog", },
      ]),
      JsonBody(post),
    ],
    title="Catalog API",
    version="1",
  )
  let get : @json.Json = {
    "operationId": "readCatalog",
    "responses": { "200": { "description": "Catalog" } },
  }
  assert_eq(@validation.json_at(["paths", "/catalog", "get"], mixed), Some(get))
  assert_eq(
    @validation.json_at(["paths", "/catalog", "post"], mixed),
    @validation.json_at(["paths", "/catalog", "post"], json_only),
  )
  assert_eq(
    @validation.json_at(["openapi"], mixed),
    Some(@json.Json::string("3.0.3")),
  )
}

///|
test "static document checks application info before looking up selected routes" {
  let app = @web.App::new()
  let rejected = try
    @openapi.named_static_operation_document(
      app,
      [
        Get(name="missing", responses=[{ status: 200, description: "Catalog", }]),
      ],
      title=" ",
      version="1",
    )
  catch {
    @openapi.NamedDocumentError::BlankTitle => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(rejected)
}
