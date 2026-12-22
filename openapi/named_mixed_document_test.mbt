///|
test "mixed document preserves static and contract operations alongside an explicit template" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .try_post("/catalog", _ => @web.Response::text("added"))
    .try_get("/catalog/{item}", _ => @web.Response::text("item"))
    .name_route("readCatalog", @http.Get, "/catalog")
    .name_route("addItem", @http.Post, "/catalog")
    .name_route("readItem", @http.Get, "/catalog/{item}")
  let contract = @validation.JsonObjectContract::new([
    { name: "title", kind: String, required: true, },
  ])
  let document = @openapi.named_mixed_operation_document(
    app,
    [
      Static(
        Get(name="readCatalog", responses=[
          { status: 200, description: "Catalog", },
        ]),
      ),
    ],
    [
      {
        name: "addItem",
        body: contract,
        body_required: true,
        responses: [{ status: 201, description: "Created", }],
      },
    ],
    [
      {
        name: "readItem",
        parameters: [{ name: "item", kind: String, required: true, }],
        responses: [{ status: 200, description: "Item", }],
      },
    ],
    title="Catalog",
    version="1",
  )
  assert_eq(
    @validation.json_at(["paths", "/catalog", "get", "operationId"], document),
    Some("readCatalog"),
  )
  assert_eq(
    @validation.json_at(
      [
        "paths", "/catalog", "post", "requestBody", "content", "application/json",
        "schema",
      ],
      document,
    ),
    Some(contract.schema()),
  )
  let expected : Json = [
    {
      "name": "item",
      "in": "path",
      "required": true,
      "schema": { "type": "string", "minLength": 1 },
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
test "mixed document refuses repeated operation IDs" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", _ => @web.Response::text("item"))
    .name_route("readItem", @http.Get, "/catalog/{item}")
  let declaration : @openapi.NamedDynamicGet = {
    name: "readItem",
    parameters: [{ name: "item", kind: String, required: true, }],
    responses: [{ status: 200, description: "Item", }],
  }
  let rejected = try
    @openapi.named_mixed_operation_document(
      app,
      [],
      [],
      [declaration, declaration],
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedPathsError::DuplicateOperationId(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("readItem"))
}

///|
test "mixed document refuses equivalent path templates regardless of parameter names" {
  let app = @web.App::new()
    .try_get("/catalog/{item}", _ => @web.Response::text("item"))
    .try_get("/catalog/{name}", _ => @web.Response::text("name"))
    .name_route("readItem", @http.Get, "/catalog/{item}")
    .name_route("readName", @http.Get, "/catalog/{name}")
  let rejected = try
    @openapi.named_mixed_operation_document(
      app,
      [],
      [],
      [
        {
          name: "readItem",
          parameters: [{ name: "item", kind: String, required: true, }],
          responses: [{ status: 200, description: "Item", }],
        },
        {
          name: "readName",
          parameters: [{ name: "name", kind: String, required: true, }],
          responses: [{ status: 200, description: "Name", }],
        },
      ],
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedMixedDocumentError::EquivalentDynamicPaths(first, second) =>
      Some((first, second))
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some(("/catalog/{item}", "/catalog/{name}")))
}

///|
test "mixed document keeps a percent-encoded literal distinct from a capture" {
  let app = @web.App::new()
    .try_get("/catalog/%7Bitem%7D", _ => @web.Response::text("literal"))
    .try_get("/catalog/{item}", _ => @web.Response::text("item"))
    .name_route("literal", @http.Get, "/catalog/%7Bitem%7D")
    .name_route("capture", @http.Get, "/catalog/{item}")
  let document = @openapi.named_mixed_operation_document(
    app,
    [
      Static(
        Get(name="literal", responses=[{ status: 200, description: "Literal", }]),
      ),
    ],
    [],
    [
      {
        name: "capture",
        parameters: [{ name: "item", kind: String, required: true, }],
        responses: [{ status: 200, description: "Capture", }],
      },
    ],
    title="Catalog",
    version="1",
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/%7Bitem%7D", "get", "operationId"],
      document,
    ),
    Some("literal"),
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "get", "operationId"],
      document,
    ),
    Some("capture"),
  )
}

///|
test "dynamic PATCH declaration refuses a differently named route method" {
  let app = @web.App::new()
    .try_post("/catalog/{item}", _ => @web.Response::text("item"))
    .name_route("writeItem", @http.Post, "/catalog/{item}")
  let contract = @validation.JsonObjectContract::new([])
  let rejected = try
    @openapi.named_mixed_operation_document(
      app,
      [],
      [],
      [],
      dynamic_patches=[
        {
          name: "writeItem",
          parameters: [{ name: "item", kind: String, required: true, }],
          body: contract,
          body_required: true,
          responses: [{ status: 200, description: "Updated", }],
        },
      ],
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedPathsError::UnsupportedMethod(verb) => Some(verb)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("POST"))
}
