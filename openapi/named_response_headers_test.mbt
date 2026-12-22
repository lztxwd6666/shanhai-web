///|
test "canonical aggregate adds response headers beside status and media" {
  let app = @web.App::new()
    .try_get("/item", _ => @web.Response::text("Item"))
    .name_route("item", @http.Get, "/item")
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "item",
      body: None,
      responses: [{ status: 200, description: "Item", }],
    },
  ]
  let header : Json = { "schema": { "type": "string" } }
  let document = @openapi.named_route_document(
    app,
    declarations[:],
    media=Map([
      (
        "item",
        {
          request: None,
          responses: Map([(200, Map([("text/plain", { "type": "string" })]))]),
        },
      ),
    ]),
    response_headers=Map([("item", Map([(200, Map([("ETag", header)]))]))]),
    title="Items",
    version="1",
  )
  let expected : Json = {
    "description": "Item",
    "headers": { "ETag": header },
    "content": { "text/plain": { "schema": { "type": "string" } } },
  }
  assert_eq(
    @validation.json_at(["paths", "/item", "get", "responses", "200"], document),
    Some(expected),
  )
  assert_eq(
    @openapi.named_contract_routes_document(
      app,
      declarations[:],
      title="Items",
      version="1",
    ),
    @openapi.named_route_document(
      app,
      declarations[:],
      title="Items",
      version="1",
    ),
  )
}

///|
test "response headers belong to selected operations and exact declared status" {
  let app = @web.App::new()
    .try_get("/item", _ => @web.Response::text("Item"))
    .name_route("item", @http.Get, "/item")
  let header : Json = { "schema": { "type": "string" } }
  for
    entry in [
      ("other", 200, Map([("ETag", header)]), "operation"),
      ("item", 201, Map([("ETag", header)]), "status"),
      ("item", 200, Map([("ETag", header), ("etag", header)]), "duplicate"),
      ("item", 200, Map([("Content-Type", header)]), "name"),
    ] {
    let (operation, status, headers, expected) = entry
    let result = try
      @openapi.named_route_document(
        app,
        [
          {
            name: "item",
            body: None,
            responses: [{ status: 200, description: "Item", }],
          },
        ],
        response_headers=Map([(operation, Map([(status, headers)]))]),
        title="Items",
        version="1",
      )
    catch {
      @openapi.NamedMixedResponseError::UnknownResponseOperation(_) =>
        "operation"
      @openapi.NamedMixedResponseError::UnknownResponseStatus(..) => "status"
      @openapi.NamedResponseHeaderError::DuplicateName(_) => "duplicate"
      @openapi.NamedResponseHeaderError::InvalidName(_) => "name"
      err => raise err
    } noraise {
      _ => "accepted"
    }
    assert_eq(result, expected)
  }
}
