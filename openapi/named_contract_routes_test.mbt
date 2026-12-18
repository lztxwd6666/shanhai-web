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

///|
test "aggregated response contracts preserve explicit descriptions and refuse undeclared statuses" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", _ => @web.Response::json({ "title": "Oak" }))
    .name_route("read", @http.Get, "/catalog/{item}")
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "read",
      body: None,
      responses: [{ status: 200, description: "Item", }],
    },
  ]
  let contract = @validation.JsonObjectContract::new(
    [{ name: "title", kind: String, required: true, }],
    lengths=Map([("title", @validation.JsonStringLength::new(min=2))]),
  )
  let document = @openapi.named_contract_routes_document(
    app,
    declarations[:],
    response_contracts=Map([("read", Map([(200, contract)]))]),
    title="Catalog",
    version="1",
  )
  let response : Json = {
    "description": "Item",
    "content": { "application/json": { "schema": contract.schema() } },
  }
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "get", "responses", "200"],
      document,
    ),
    Some(response),
  )
  let rejected = try
    @openapi.named_contract_routes_document(
      app,
      declarations[:],
      response_contracts=Map([("read", Map([(201, contract)]))]),
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedMixedResponseError::UnknownResponseStatus(operation~, status~) =>
      Some((operation, status))
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some(("read", 201)))
}

///|
test "aggregated GET query fields preserve the generated path parameter" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", _ => @web.Response::text("item"))
    .name_route("read", @http.Get, "/catalog/{item}")
  let document = @openapi.named_contract_routes_document(
    app,
    [
      {
        name: "read",
        body: None,
        responses: [{ status: 200, description: "Item", }],
      },
    ],
    query_fields=Map([
      ("read", [{ name: "locale", kind: String, required: true, }]),
    ]),
    title="Catalog",
    version="1",
  )
  let expected : Json = [
    {
      "name": "item",
      "in": "path",
      "required": true,
      "schema": { "type": "string" },
    },
    {
      "name": "locale",
      "in": "query",
      "required": true,
      "schema": { "type": "string" },
    },
  ]
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "get", "parameters"],
      document,
    ),
    Some(expected),
  )
}

///|
test "explicit HEAD documents descriptions and refuses response body contracts" {
  let app = @web.App::new()
    .try_route(@http.Head, "/catalog/{item}", _ => {
      @web.Response::text("queued").status(202)
    })
    .name_route("headItem", @http.Head, "/catalog/{item}")
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "headItem",
      body: None,
      responses: [{ status: 202, description: "Queued", }],
    },
  ]
  let document = @openapi.named_contract_routes_document(
    app,
    declarations[:],
    title="Catalog",
    version="1",
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "head", "responses", "202", "description"],
      document,
    ),
    Some("Queued"),
  )
  assert_eq(
    @validation.json_at(["paths", "/catalog/{item}", "get"], document),
    None,
  )
  let contract = @validation.JsonObjectContract::new([])
  let rejected = try
    @openapi.named_contract_routes_document(
      app,
      declarations[:],
      response_contracts=Map([("headItem", Map([(202, contract)]))]),
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedPathsError::UnsupportedMethod(verb) => Some(verb)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("HEAD"))
}
