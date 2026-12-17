///|
test "one GET documents explicit response shapes and description-only statuses" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("not inferred"))
    .name_route("readCatalog", @http.Get, "/catalog")
  let fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
  ]
  let schema = @validation.json_object_schema(fields[:])
  let paths = @openapi.named_get_json_response_paths(app, "readCatalog", [
    {
      response: { status: 200, description: "Catalog", },
      fields: Some(fields),
    },
    { response: { status: 204, description: "No content", }, fields: None, },
  ])
  let expected : @json.Json = {
    "/catalog": {
      "get": {
        "operationId": "readCatalog",
        "responses": {
          "200": {
            "description": "Catalog",
            "content": { "application/json": { "schema": schema } },
          },
          "204": { "description": "No content" },
        },
      },
    },
  }
  assert_eq(paths, expected)
}

///|
test "one GET rejects declared body for a no-content response" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("not inferred"))
    .name_route("readCatalog", @http.Get, "/catalog")
  let rejected = try
    @openapi.named_get_json_response_paths(app, "readCatalog", [
      {
        response: { status: 204, description: "No content", },
        fields: Some([]),
      },
    ])
  catch {
    @openapi.NamedJsonResponseError::NoContentStatus(status) => Some(status)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some(204))
}
