///|
test "mixed response fields cannot add operations or statuses or overwrite content" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .name_route("read", @http.Get, "/catalog")
  let fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
  ]
  for
    (name, status, expected) in [
      ("missing", 200, "operation"),
      ("read", 404, "status"),
      ("read", 200, "content"),
      ("read", 204, "bodyless"),
    ] {
    let actual = try
      @openapi.named_mixed_operation_document(
        app,
        [
          GetWithMetadata(name="read", query=[], responses=[
            {
              response: { status: 200, description: "Catalog", },
              fields: Some(fields),
            },
            { response: { status: 204, description: "Empty", }, fields: None, },
          ]),
        ],
        [],
        [],
        response_fields=Map([(name, Map([(status, fields)]))]),
        title="Catalog",
        version="1",
      )
    catch {
      @openapi.NamedMixedResponseError::UnknownResponseOperation(_) =>
        "operation"
      @openapi.NamedMixedResponseError::UnknownResponseStatus(..) => "status"
      @openapi.NamedMixedResponseError::ResponseContentAlreadyDeclared(..) =>
        "content"
      @openapi.NamedJsonResponseError::NoContentStatus(_) => "bodyless"
      error => raise error
    } noraise {
      _ => "accepted"
    }
    assert_eq(actual, expected)
  }
}

///|
test "array response cannot replace an object declared for the same status" {
  let app = @web.App::new()
    .try_get("/items", _ => @web.Response::text("items"))
    .name_route("list", @http.Get, "/items")
  let contract = @validation.JsonObjectContract::new([])
  let result = try
    @openapi.named_mixed_operation_document(
      app,
      [
        Static(
          Get(name="list", responses=[{ status: 200, description: "Items", }]),
        ),
      ],
      [],
      [],
      response_fields=Map([("list", Map([(200, [])]))]),
      response_array_items=Map([("list", Map([(200, contract)]))]),
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedMixedResponseError::ResponseContentAlreadyDeclared(
      operation~,
      status~,
    ) => Some((operation, status))
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(result, Some(("list", 200)))
}
