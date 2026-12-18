///|
test "contract route aggregation rejects unsupported methods and missing body metadata" {
  let app = @web.App::new()
    .try_post("/catalog/{item}", _ => @web.Response::text("item"))
    .try_delete("/catalog/{item}", _ => @web.Response::text("removed"))
    .name_route("create", @http.Post, "/catalog/{item}")
    .name_route("remove", @http.Delete, "/catalog/{item}")
  for (name, expected) in [("create", "missing body"), ("remove", "DELETE")] {
    let result = try
      @openapi.named_contract_routes_document(
        app,
        [
          {
            name,
            body: None,
            responses: [{ status: 200, description: "OK", }],
          },
        ],
        title="Catalog",
        version="1",
      )
    catch {
      @openapi.NamedRouteContractError::MissingBody(_) => "missing body"
      @openapi.NamedPathsError::UnsupportedMethod(verb) => verb
      error => raise error
    } noraise {
      _ => "accepted"
    }
    assert_eq(result, expected)
  }
}
