///|
test "canonical named document emits referenced local schema components" {
  let app = @web.App::new()
    .try_get("/report", _ => @web.Response::text("done"))
    .name_route("report", @http.Get, "/report")
  let receipt : Json = { "type": "string" }
  let reference : Json = { "$ref": "#/components/schemas/Receipt" }
  let docs = @openapi.named_route_document(
    app,
    [
      {
        name: "report",
        body: None,
        responses: [{ status: 200, description: "Receipt", }],
      },
    ],
    media=Map([
      (
        "report",
        {
          request: None,
          responses: Map([(200, Map([("text/plain", reference)]))]),
        },
      ),
    ]),
    schema_components=Map([("Receipt", receipt)]),
    title="Report",
    version="1",
  )
  assert_eq(
    @validation.json_at(["components", "schemas", "Receipt"], docs),
    Some(receipt),
  )
  assert_eq(
    @validation.json_at(
      [
        "paths", "/report", "get", "responses", "200", "content", "text/plain", "schema",
      ],
      docs,
    ),
    Some(reference),
  )
}
