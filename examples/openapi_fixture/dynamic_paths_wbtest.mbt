///|
fn expected_single_segment_schema() -> Json {
  {
    "type": "string",
    "minLength": 1,
    "not": {
      "anyOf": [
        { "enum": [".", ".."] },
        { "pattern": "[/\\\\\\u0000-\\u001F\\u007F]" },
      ],
    },
  }
}

///|
test "put a named dynamic GET fragment in an OpenAPI document" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", req => {
      @web.Response::text(req.param("item").unwrap_or(""))
    })
    .name_route("readItem", @http.Get, "/catalog/{item}")
  let paths = @openapi.named_dynamic_get_paths(
    app,
    "readItem",
    [{ name: "item", kind: String, required: true, }],
    [{ status: 200, description: "Catalog item", }],
  )
  let document : Json = {
    "openapi": "3.0.3",
    "info": { "title": "Catalog lookup", "version": "1" },
    "paths": paths,
  }
  assert_eq(document, {
    "openapi": "3.0.3",
    "info": { "title": "Catalog lookup", "version": "1" },
    "paths": {
      "/catalog/{item}": {
        "get": {
          "operationId": "readItem",
          "responses": { "200": { "description": "Catalog item" } },
          "parameters": [
            {
              "name": "item",
              "in": "path",
              "required": true,
              "schema": expected_single_segment_schema(),
            },
          ],
        },
      },
    },
  })
}
