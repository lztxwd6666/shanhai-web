///|
test "named JSON operation combines selected request and response declarations" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .try_post("/notes", _ => @web.Response::text("not documented"))
    .name_route("addItem", @http.Post, "/catalog")
    .name_route("addNote", @http.Post, "/notes")
  let paths = @openapi.named_json_operation_paths(app, [
    {
      body: { name: "addItem", fields: [], body_required: true, },
      responses: [{ status: 201, description: "Created", }],
    },
  ])
  let expected : @json.Json = {
    "/catalog": {
      "post": {
        "operationId": "addItem",
        "requestBody": {
          "required": true,
          "content": {
            "application/json": {
              "schema": { "type": "object", "properties": {} },
            },
          },
        },
        "responses": { "201": { "description": "Created" } },
      },
    },
  }
  assert_eq(paths, expected)
}

///|
test "named JSON operation rejects missing response descriptions" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog")
  let rejected = try
    @openapi.named_json_operation_paths(app, [
      {
        body: { name: "addItem", fields: [], body_required: true, },
        responses: [],
      },
    ])
  catch {
    @openapi.ResponseDescriptionError::EmptyResponses => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(rejected)
}
