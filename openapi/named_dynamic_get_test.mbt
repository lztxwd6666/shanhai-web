///|
fn expected_single_segment_schema() -> Json {
  {
    "type": "string",
    "minLength": 1,
    "not": {
      "anyOf": [
        { "enum": [".", ".."] },
        { "pattern": "[/\\\\\\u0000-\\u001F\\u007F]" },
      ],
    },
  }
}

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
            "schema": expected_single_segment_schema(),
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

///|
test "named dynamic GET exports constrained capture patterns" {
  let app = @web.App::new()
    .try_get("/items/{id:\\d+}", _ => @web.Response::text("not inferred"))
    .name_route("readItem", @http.Get, "/items/{id:\\d+}")
  let fields : Array[@validation.JsonField] = [
    { name: "id", kind: String, required: true, },
  ]
  let document = @openapi.named_dynamic_get_paths(app, "readItem", fields[:], [
    { status: 200, description: "Item", },
  ])
  guard document is @json.Object(paths) &&
    paths.get("/items/{id}") is Some(@json.Object(item)) &&
    item.get("get") is Some(@json.Object(operation)) &&
    operation.get("parameters") is Some(@json.Array(parameters)) &&
    parameters is [@json.Object(parameter)] &&
    parameter.get("schema") is Some(@json.Object(schema)) else {
    abort("missing constrained path parameter")
  }
  assert_eq(schema.get("pattern"), Some(@json.Json::string("^[0-9]+$")))
}
