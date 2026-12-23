///|
test "contract route aggregation rejects unsupported methods and missing body metadata" {
  let app = @web.App::new()
    .try_post("/catalog/{item}", _ => @web.Response::text("item"))
    .try_route(@http.Trace, "/catalog/{item}", _ => @web.Response::no_content())
    .name_route("create", @http.Post, "/catalog/{item}")
    .name_route("trace", @http.Trace, "/catalog/{item}")
  for (name, expected) in [("create", "missing body"), ("trace", "TRACE")] {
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
      "schema": { "type": "string", "minLength": 1 },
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

///|
test "named DELETE is documented without a request body and rejects one" {
  let app = @web.App::new()
    .try_delete("/catalog/{item}", _ => @web.Response::no_content())
    .name_route("deleteItem", @http.Delete, "/catalog/{item}")
  let response : Array[@openapi.ResponseDescription] = [
    { status: 204, description: "Item deleted", },
  ]
  let document = @openapi.named_contract_routes_document(
    app,
    [{ name: "deleteItem", body: None, responses: response, }],
    title="Catalog",
    version="1",
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "delete", "responses", "204", "description"],
      document,
    ),
    Some("Item deleted"),
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "delete", "requestBody"],
      document,
    ),
    None,
  )
  let contract = @validation.JsonObjectContract::new([])
  let rejected = try
    @openapi.named_contract_routes_document(
      app,
      [
        {
          name: "deleteItem",
          body: Some((contract, true)),
          responses: response,
        },
      ],
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedRouteContractError::UnexpectedBody(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("deleteItem"))
}

///|
test "aggregated string query contract keeps its field constraints and rejects overlap" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", _ => @web.Response::text("catalog"))
    .name_route("lookup", @http.Get, "/catalog/{item}")
  let locale : @validation.JsonField = {
    name: "locale",
    kind: String,
    required: true,
  }
  let contract = @validation.JsonObjectContract::new(
    [locale],
    lengths=Map([("locale", @validation.JsonStringLength::new(min=1))]),
  )
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "lookup",
      body: None,
      responses: [{ status: 200, description: "Item", }],
    },
  ]
  let contracts = Map([("lookup", contract)])
  let doc = @openapi.named_contract_routes_document(
    app,
    declarations[:],
    query_contracts=contracts,
    title="Catalog",
    version="1",
  )
  let expected : Json = {
    "name": "locale",
    "in": "query",
    "required": true,
    "schema": { "type": "string", "minLength": 1 },
  }
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "get", "parameters", "1"],
      doc,
    ),
    Some(expected),
  )
  let duplicate = try
    @openapi.named_contract_routes_document(
      app,
      declarations[:],
      query_contracts=contracts,
      query_fields=Map([("lookup", [locale])]),
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedQueryError::DuplicateParameter(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(duplicate, Some("locale"))
}

///|
test "aggregated header contract preserves string bounds and rejects case variants" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .name_route("lookup", @http.Get, "/catalog")
  let actor : @validation.JsonField = {
    name: "X-Actor",
    kind: String,
    required: false,
  }
  let contract = @validation.JsonObjectContract::new(
    [actor],
    lengths=Map([("X-Actor", @validation.JsonStringLength::new(min=2, max=24))]),
  )
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "lookup",
      body: None,
      responses: [{ status: 200, description: "Catalog", }],
    },
  ]
  let contracts = Map([("lookup", contract)])
  let doc = @openapi.named_contract_routes_document(
    app,
    declarations[:],
    header_contracts=contracts,
    title="Catalog",
    version="1",
  )
  let expected : Json = {
    "name": "X-Actor",
    "in": "header",
    "required": false,
    "schema": { "type": "string", "minLength": 2, "maxLength": 24 },
  }
  assert_eq(
    @validation.json_at(["paths", "/catalog", "get", "parameters", "0"], doc),
    Some(expected),
  )
  let duplicate = try
    @openapi.named_contract_routes_document(
      app,
      declarations[:],
      header_contracts=contracts,
      header_fields=Map([("lookup", [{ ..actor, name: "x-actor", }])]),
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedHeaderError::DuplicateParameter(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(duplicate, Some("X-Actor"))
}

///|
test "write query contracts coexist with request bodies without widening legacy query fields" {
  let app = @web.App::new()
    .try_patch("/catalog/{item}", _ => @web.Response::text("updated"))
    .name_route("update", @http.Patch, "/catalog/{item}")
  let body = @validation.JsonObjectContract::new([
    { name: "title", kind: String, required: false, },
  ])
  let mode : @validation.JsonField = {
    name: "mode",
    kind: String,
    required: false,
  }
  let mode_rule = @validation.JsonFieldRule::String(
    @validation.JsonStringRule::new(one_of=["validate"]),
  )
  let query = @validation.JsonObjectContract::new(
    [mode],
    rules=Map([("mode", mode_rule)]),
  )
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "update",
      body: Some((body, true)),
      responses: [{ status: 200, description: "Updated", }],
    },
  ]
  let document = @openapi.named_contract_routes_document(
    app,
    declarations[:],
    query_contracts=Map([("update", query)]),
    title="Catalog",
    version="1",
  )
  let expected : Json = {
    "name": "mode",
    "in": "query",
    "required": false,
    "schema": { "type": "string", "enum": ["validate"] },
  }
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "patch", "parameters", "1"],
      document,
    ),
    Some(expected),
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "patch", "requestBody", "required"],
      document,
    ),
    Some(true),
  )
  let rejected = try
    @openapi.named_contract_routes_document(
      app,
      declarations[:],
      query_fields=Map([("update", [mode])]),
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedPathsError::UnsupportedMethod(verb) => Some(verb)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("PATCH"))
}

///|
test "canonical bodyless command documents a capture and a 204 without content" {
  let app = @web.App::new()
    .try_post("/report/{id}/publish", _ => @web.Response::no_content())
    .name_route("publish", @http.Post, "/report/{id}/publish")
  let doc = @openapi.named_route_document(
    app,
    [
      {
        name: "publish",
        body: None,
        responses: [{ status: 204, description: "Published", }],
      },
    ],
    bodyless_operations=Set(["publish"]),
    title="Report",
    version="1",
  )
  let path = ["paths", "/report/{id}/publish", "post"]
  assert_eq(@validation.json_at(path + ["requestBody"], doc), None)
  assert_eq(
    @validation.json_at(path + ["responses", "204"], doc),
    Some({ "description": "Published" }),
  )
  assert_eq(@validation.json_at(path + ["operationId"], doc), Some("publish"))
}

///|
test "aggregated query supports an explicit Boolean beside a shared string contract" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", _ => @web.Response::text("catalog"))
    .name_route("lookup", @http.Get, "/catalog/{item}")
  let locale : @validation.JsonField = {
    name: "locale",
    kind: String,
    required: true,
  }
  let contract = @validation.JsonObjectContract::new(
    [locale],
    lengths=Map([("locale", @validation.JsonStringLength::new(min=1))]),
  )
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "lookup",
      body: None,
      responses: [{ status: 200, description: "Item", }],
    },
  ]
  let contracts = Map([("lookup", contract)])
  let doc = @openapi.named_contract_routes_document(
    app,
    declarations[:],
    query_contracts=contracts,
    query_fields=Map([
      ("lookup", [{ name: "include_note", kind: Boolean, required: false, }]),
    ]),
    title="Catalog",
    version="1",
  )
  let expected : Json = {
    "name": "locale",
    "in": "query",
    "required": true,
    "schema": { "type": "string", "minLength": 1 },
  }
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "get", "parameters", "2"],
      doc,
    ),
    Some(expected),
  )
  let boolean : Json = {
    "name": "include_note",
    "in": "query",
    "required": false,
    "schema": { "type": "boolean" },
  }
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "get", "parameters", "1"],
      doc,
    ),
    Some(boolean),
  )
}

///|
test "nullable JSON strings do not become query or header parameters" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .name_route("lookup", @http.Get, "/catalog")
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "lookup",
      body: None,
      responses: [{ status: 200, description: "Catalog", }],
    },
  ]
  let contract = @validation.JsonObjectContract::new(
    [{ name: "note", kind: String, required: false, }],
    nullable_strings=["note"],
  )
  let contracts = Map([("lookup", contract)])
  for as_query in [true, false] {
    let name = try
      @openapi.named_contract_routes_document(
        app,
        declarations[:],
        query_contracts=if as_query { contracts } else { Map([]) },
        header_contracts=if as_query { Map([]) } else { contracts },
        title="Catalog",
        version="1",
      )
    catch {
      @openapi.NamedQueryError::UnsupportedKind(name) if as_query => name
      @openapi.NamedHeaderError::UnsupportedKind(name) if !as_query => name
      error => raise error
    } noraise {
      _ => "accepted"
    }
    assert_eq(name, "note")
  }
}
