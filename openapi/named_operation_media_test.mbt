///|
test "named media aggregation preserves shared path and distinct schemas" {
  let app = @web.App::new()
    .try_post("/items/{group}", _ => @web.Response::text("Created").status(201))
    .name_route("batch", @http.Post, "/items/{group}")
  let schema : Json = { "type": "array", "items": { "type": "string" } }
  let plain : Json = { "type": "string" }
  let response : Json = {
    "description": "Created",
    "content": { "text/plain": { "schema": plain } },
  }
  let doc = @openapi.named_contract_media_document(
    app,
    [
      {
        name: "batch",
        body: None,
        responses: [{ status: 201, description: "Created", }],
      },
    ],
    Map([
      (
        "batch",
        {
          request: Some((Map([("application/json", schema)]), true)),
          responses: Map([(201, Map([("text/plain", plain)]))]),
        },
      ),
    ]),
    title="Items",
    version="1",
  )
  let request : Json = {
    "required": true,
    "content": { "application/json": { "schema": schema } },
  }
  assert_eq(
    @validation.json_at(["paths", "/items/{group}", "post", "requestBody"], doc),
    Some(request),
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/items/{group}", "post", "responses", "201"],
      doc,
    ),
    Some(response),
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/items/{group}", "post", "parameters", "0", "name"],
      doc,
    ),
    Some(@json.Json::string("group")),
  )
}

///|
test "named media is limited to declared operations and statuses without replacing content" {
  let app = @web.App::new()
    .try_get("/items", _ => @web.Response::text("Items"))
    .try_route(@http.Head, "/items", _ => @web.Response::no_content())
    .name_route("list", @http.Get, "/items")
    .name_route("head", @http.Head, "/items")
  let plain : Map[String, Json] = Map([("text/plain", { "type": "string" })])
  // The second declaration really overlaps; text/plain is disjoint.
  let same_json : Map[String, Json] = Map([
    ("APPLICATION/JSON", { "type": "object" }),
  ])
  let object = @validation.JsonObjectContract::new([])
  let cases : Array[
    (String, Int32, String, @openapi.NamedOperationMedia, String),
  ] = [
    (
      "list",
      200,
      "other",
      { request: None, responses: Map([(200, plain)]), },
      "operation",
    ),
    (
      "list",
      200,
      "list",
      { request: None, responses: Map([(201, plain)]), },
      "status",
    ),
    (
      "list",
      200,
      "list",
      { request: None, responses: Map([(200, same_json)]), },
      "duplicate",
    ),
    (
      "list",
      204,
      "list",
      { request: None, responses: Map([(204, plain)]), },
      "bodyless status",
    ),
    (
      "list",
      200,
      "list",
      { request: Some((plain, true)), responses: Map([]), },
      "bodyless method",
    ),
    (
      "head",
      200,
      "head",
      { request: None, responses: Map([(200, plain)]), },
      "HEAD",
    ),
  ]
  for (name, declared_status, key, value, expect) in cases {
    let response_contracts = if expect == "duplicate" {
      Map([("list", Map([(200, object)]))])
    } else {
      Map([])
    }
    let outcome = try
      @openapi.named_contract_media_document(
        app,
        [
          {
            name,
            body: None,
            responses: [{ status: declared_status, description: "Items", }],
          },
        ],
        Map([(key, value)]),
        response_contracts~,
        title="Items",
        version="1",
      )
    catch {
      @openapi.NamedOperationError::UnknownRouteName(_) => "operation"
      @openapi.NamedMixedResponseError::UnknownResponseStatus(..) => "status"
      @openapi.NamedMixedResponseError::ResponseContentAlreadyDeclared(..) =>
        "duplicate"
      @openapi.NamedJsonResponseError::NoContentStatus(_) => "bodyless status"
      @openapi.NamedRouteContractError::UnexpectedBody(_) => "bodyless method"
      @openapi.NamedPathsError::UnsupportedMethod(verb) => verb
      err => raise err
    } noraise {
      _ => "accepted"
    }
    assert_eq(outcome, expect)
  }
}

///|
test "named media composes disjoint text with the shared JSON object contract" {
  let app = @web.App::new()
    .try_get("/items", _ => @web.Response::text("Items"))
    .name_route("list", @http.Get, "/items")
  let contract = @validation.JsonObjectContract::new([
    { name: "title", kind: String, required: true, },
  ]).closed()
  let plain : Json = { "type": "string" }
  let document = @openapi.named_route_document(
    app,
    [
      {
        name: "list",
        body: None,
        responses: [{ status: 200, description: "Items", }],
      },
    ],
    media=Map([
      (
        "list",
        {
          request: None,
          responses: Map([(200, Map([("text/plain", plain)]))]),
        },
      ),
    ]),
    response_contracts=Map([("list", Map([(200, contract)]))]),
    title="Items",
    version="1",
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/items", "get", "responses", "200", "content"],
      document,
    ),
    Some({
      "application/json": { "schema": contract.schema() },
      "text/plain": { "schema": plain },
    }),
  )
}
