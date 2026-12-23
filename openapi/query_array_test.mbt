///|
test "named query contract emits exploded repeated string fields" {
  let app = @web.App::new()
    .try_get("/books", _ => @web.Response::text("Books"))
    .name_route("books", @http.Get, "/books")
  let contract = @validation.JsonObjectContract::new(
    [{ name: "title", kind: Array, required: true, }],
    rules=Map([
      (
        "title",
        @validation.JsonFieldRule::Array(
          @validation.JsonArrayRule::new(
            min=1,
            max=3,
            items=@validation.JsonFieldRule::Kind(String),
          ),
        ),
      ),
    ]),
  )
  let document = @openapi.named_route_document(
    app,
    [
      {
        name: "books",
        body: None,
        responses: [{ status: 200, description: "Books", }],
      },
    ],
    query_contracts=Map([("books", contract)]),
    title="Books",
    version="1",
  )
  assert_eq(
    @validation.json_at(["paths", "/books", "get", "parameters", "0"], document),
    Some({
      "name": "title",
      "in": "query",
      "required": true,
      "style": "form",
      "explode": true,
      "schema": {
        "type": "array",
        "minItems": 1,
        "maxItems": 3,
        "items": { "type": "string" },
      },
    }),
  )
}
