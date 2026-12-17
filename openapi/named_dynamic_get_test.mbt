///|
test "named dynamic GET preserves canonical literals and explicitly declares each capture" {
  let app = @web.App::new()
    .try_get("/%63atalog/café/{item}/", _ => {
      @web.Response::text("not inferred")
    })
    .name_route("readItem", @http.Get, "/%63atalog/café/{item}/")
  let fields : Array[@validation.JsonField] = [
    { name: "item", kind: String, required: true, },
  ]
  let expected : @json.Json = {
    "/catalog/caf%C3%A9/{item}/": {
      "get": {
        "operationId": "readItem",
        "responses": { "200": { "description": "Item" } },
        "parameters": [
          {
            "name": "item",
            "in": "path",
            "required": true,
            "schema": { "type": "string" },
          },
        ],
      },
    },
  }
  assert_eq(
    @openapi.named_dynamic_get_paths(app, "readItem", fields[:], [
      { status: 200, description: "Item", },
    ]),
    expected,
  )
}

///|
test "named dynamic GET requires exactly the declared required string captures" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", _ => @web.Response::text("not inferred"))
    .name_route("readItem", @http.Get, "/catalog/{item}")
  let responses : Array[@openapi.ResponseDescription] = [
    { status: 200, description: "Item", },
  ]
  let err = try
    @openapi.named_dynamic_get_paths(app, "readItem", [], responses[:])
  catch {
    @openapi.NamedDynamicGetError::MissingParameter(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(err, Some("item"))
  let err = try
    @openapi.named_dynamic_get_paths(
      app,
      "readItem",
      [{ name: "item", kind: String, required: false, }],
      responses[:],
    )
  catch {
    @openapi.NamedDynamicGetError::InvalidParameter(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(err, Some("item"))
  let err = try
    @openapi.named_dynamic_get_paths(
      app,
      "readItem",
      [
        { name: "item", kind: String, required: true, },
        { name: "edition", kind: String, required: true, },
      ],
      responses[:],
    )
  catch {
    @openapi.NamedDynamicGetError::UnexpectedParameter(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(err, Some("edition"))
}
