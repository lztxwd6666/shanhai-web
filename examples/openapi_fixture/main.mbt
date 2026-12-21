///|
fn catalog_contract() -> @validation.JsonObjectContract raise {
  let fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
    { name: "state", kind: String, required: false, },
    { name: "priority", kind: Number, required: false, },
    { name: "tags", kind: Array, required: false, },
  ]
  let rules = Map([
    (
      "state",
      @validation.JsonFieldRule::String(
        @validation.JsonStringRule::new(one_of=["draft", "published"]),
      ),
    ),
    (
      "priority",
      @validation.JsonFieldRule::Integer(
        @validation.JsonNumberRule::new(min=1.0, max=5.0, integer=true),
      ),
    ),
    (
      "tags",
      @validation.JsonFieldRule::Array(
        @validation.JsonArrayRule::new(
          min=1,
          max=2,
          items=@validation.JsonFieldRule::Kind(String),
        ),
      ),
    ),
  ])
  @validation.JsonObjectContract::new(
    fields[:],
    lengths=Map([("title", @validation.JsonStringLength::new(min=2, max=3))]),
    rules~,
  )
}

///|
fn import_details() -> @validation.JsonObjectProperty {
  {
    name: "details",
    required: false,
    fields: [{ name: "edition", kind: Number, required: true, }],
  }
}

///|
fn import_responses() -> Array[@openapi.ResponseDescription] {
  [
    { status: 200, description: "Catalog import received", },
    { status: 422, description: "Validation failed", },
  ]
}

///|
fn catalog_app(contract : @validation.JsonObjectContract) -> @web.App raise {
  @web.App::new()
  .try_get("/catalog", _ => @web.Response::json({ "title": "A🌿" }))
  .try_get("/catalog/items", _ => {
    @web.Response::json([{ "title": "A🌿" }, { "title": "Oak" }])
  })
  .try_post("/catalog/import", req => {
    let body : Json = req.json()
    let issues = @validation.validate_json_object_property(
      body,
      import_details(),
    )
    if issues.is_empty() {
      @web.Response::json(body)
    } else {
      @web.Response::json(@validation.errors_to_json(issues)).status(422)
    }
  })
  .try_post("/catalog", req => {
    let body : Json = req.json()
    let issues = contract.validate(body)
    if issues.is_empty() {
      @web.Response::json(body).status(201)
    } else {
      @web.Response::json(@validation.errors_to_json(issues)).status(422)
    }
  })
  .try_get("/catalog/{item}", req => {
    @web.Response::text(req.param("item").unwrap_or(""))
  })
  .try_patch("/catalog/{item}", req => {
    let body : Json = req.json()
    let issues = contract.validate(body)
    if issues.is_empty() {
      @web.Response::json(body)
    } else {
      @web.Response::json(@validation.errors_to_json(issues)).status(422)
    }
  })
  .name_route("updateItem", @http.Patch, "/catalog/{item}")
  .name_route("readItem", @http.Get, "/catalog/{item}")
  .name_route("listCatalogItems", @http.Get, "/catalog/items")
  .name_route("importCatalog", @http.Post, "/catalog/import")
  .name_route("readCatalog", @http.Get, "/catalog")
  .name_route("addItem", @http.Post, "/catalog")
}

///|
fn fixture() -> Json raise {
  let contract = catalog_contract()
  let app = catalog_app(contract)
  let item_fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
  ]
  let document = @openapi.named_mixed_operation_document(
    app,
    [
      Static(
        Get(name="listCatalogItems", responses=[
          { status: 200, description: "Catalog items", },
        ]),
      ),
      GetWithMetadata(
        name="readCatalog",
        query=[{ name: "locale", kind: String, required: false, }],
        responses=[
          {
            response: { status: 200, description: "Catalog item", },
            fields: Some([{ name: "title", kind: String, required: true, }]),
          },
        ],
      ),
    ],
    [
      {
        name: "addItem",
        body: contract,
        body_required: true,
        responses: [
          { status: 201, description: "Created", },
          { status: 422, description: "Validation failed", },
        ],
      },
    ],
    [
      {
        name: "readItem",
        parameters: [{ name: "item", kind: String, required: true, }],
        responses: [{ status: 200, description: "Catalog item by name", }],
      },
    ],
    dynamic_patches=[
      {
        name: "updateItem",
        parameters: [{ name: "item", kind: String, required: true, }],
        body: contract,
        body_required: true,
        responses: [
          { status: 200, description: "Updated", },
          { status: 422, description: "Validation failed", },
        ],
      },
    ],
    response_fields=Map([
      ("addItem", Map([(201, item_fields)])),
      ("updateItem", Map([(200, item_fields)])),
    ]),
    response_array_items=Map([("listCatalogItems", Map([(200, contract)]))]),
    title="Catalog fixture",
    version="1",
  )
  let fragment = @openapi.named_json_object_property_fragment(
    app,
    "importCatalog",
    import_details(),
    body_required=true,
  )
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) &&
    fragment is @json.Object(operation) else {
    abort("expected document and nested request fragment objects")
  }
  let import_path = app.url_for("importCatalog")
  guard !paths.contains(import_path) else {
    abort("catalog import path is already documented")
  }
  let descriptions = import_responses()
  operation["responses"] = @openapi.response_descriptions(descriptions[:])
  paths[import_path] = { "post": fragment }
  document
}

///|
fn aggregate_fixture() -> Json raise {
  let contract = catalog_contract()
  let app = catalog_app(contract)
  @openapi.named_contract_routes_document(
    app,
    [
      {
        name: "addItem",
        body: Some((contract, true)),
        responses: [
          { status: 201, description: "Created", },
          { status: 422, description: "Validation failed", },
        ],
      },
      {
        name: "readItem",
        body: None,
        responses: [{ status: 200, description: "Catalog item by name", }],
      },
      {
        name: "updateItem",
        body: Some((contract, true)),
        responses: [
          { status: 200, description: "Updated", },
          { status: 422, description: "Validation failed", },
        ],
      },
    ],
    header_fields=Map([
      (
        "readItem",
        [{ name: "X-Catalog-Actor", kind: String, required: false, }],
      ),
    ]),
    title="Aggregated catalog",
    version="1",
  )
}

///|
fn main {
  let args = @env.args()
  let artifact = try {
    if args.length() == 2 && args[1] == "aggregate" {
      aggregate_fixture()
    } else {
      fixture()
    }
  } catch {
    error => abort(error.to_string())
  }
  println(artifact.stringify())
}
