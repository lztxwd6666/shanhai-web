///|
test "explicit named OPTIONS aggregates a 204 and response headers" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", _ => @web.Response::text("item"))
    .name_route("read", @http.Get, "/catalog/{item}")
    .try_route(@http.Options, "/catalog/{item}", _ => {
      @web.Response::no_content().header("Allow", "GET, HEAD, OPTIONS")
    })
    .name_route("capabilities", @http.Options, "/catalog/{item}")
  let allow : Json = { "schema": { "type": "string" } }
  let document = @openapi.named_route_document(
    app,
    [
      {
        name: "read",
        body: None,
        responses: [{ status: 200, description: "Item", }],
      },
      {
        name: "capabilities",
        body: None,
        responses: [{ status: 204, description: "Capabilities", }],
      },
    ],
    response_headers=Map([
      ("capabilities", Map([(204, Map([("Allow", allow)]))])),
    ]),
    title="Catalog",
    version="1",
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "options", "responses", "204"],
      document,
    ),
    Some({ "description": "Capabilities", "headers": { "Allow": allow } }),
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "options", "requestBody"],
      document,
    ),
    None,
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "options", "parameters", "0", "name"],
      document,
    ),
    Some(@json.Json::string("item")),
  )
  assert_true(@openapi.audit_named_route_document(app, document).is_empty())
}
