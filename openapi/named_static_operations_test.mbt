///|
test "named GET and JSON POST share a static path without a fabricated GET body" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("readCatalog", @http.Get, "/catalog")
    .name_route("addItem", @http.Post, "/catalog")
  let post : @openapi.NamedJsonOperation = {
    body: { name: "addItem", fields: [], body_required: true, },
    responses: [{ status: 201, description: "Created", }],
  }
  let paths = @openapi.named_static_operation_paths(app, [
    Get(name="readCatalog", responses=[{ status: 200, description: "Catalog", }]),
    JsonBody(post),
  ])
  let post_paths = @openapi.named_json_operation_paths(app, [post])
  assert_eq(
    @validation.json_at(["/catalog", "post"], paths),
    @validation.json_at(["/catalog", "post"], post_paths),
  )
  let get : @json.Json = {
    "operationId": "readCatalog",
    "responses": { "200": { "description": "Catalog" } },
  }
  assert_eq(@validation.json_at(["/catalog", "get"], paths), Some(get))
}

///|
test "GET declaration cannot bind a named POST" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog")
  let rejected = try
    @openapi.named_static_operation_paths(app, [
      Get(name="addItem", responses=[{ status: 200, description: "Catalog", }]),
    ])
  catch {
    @openapi.NamedPathsError::UnsupportedMethod(verb) => Some(verb)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("POST"))
}
