///|
test "response link resolves a later selected operation without a body" {
  let app = @web.App::new()
    .try_delete("/report/{id}", _ => @web.Response::no_content())
    .try_get("/report", _ => @web.Response::text("Reports"))
    .name_route("remove", @http.Delete, "/report/{id}")
    .name_route("list", @http.Get, "/report")
  let document = @openapi.named_route_document(
    app,
    [
      {
        name: "remove",
        body: None,
        responses: [{ status: 204, description: "Removed", }],
      },
      {
        name: "list",
        body: None,
        responses: [{ status: 200, description: "Reports", }],
      },
    ],
    response_links=Map([
      (
        "remove",
        Map([
          (
            204,
            Map([
              (
                "remaining",
                {
                  operation_id: "list",
                  description: Some("Read remaining reports"),
                },
              ),
            ]),
          ),
        ]),
      ),
    ]),
    title="Reports",
    version="1",
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/report/{id}", "delete", "responses", "204"],
      document,
    ),
    Some({
      "description": "Removed",
      "links": {
        "remaining": {
          "operationId": "list",
          "description": "Read remaining reports",
        },
      },
    }),
  )
}
