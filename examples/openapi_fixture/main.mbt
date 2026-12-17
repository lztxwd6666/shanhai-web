///|
fn catalog_contract() -> @validation.JsonObjectContract raise {
  @validation.JsonObjectContract::new(
    [{ name: "title", kind: String, required: true, }],
    lengths=Map([("title", @validation.JsonStringLength::new(min=2, max=3))]),
  )
}

///|
fn catalog_app(contract : @validation.JsonObjectContract) -> @web.App raise {
  @web.App::new()
  .try_get("/catalog", _ => @web.Response::json({ "title": "A🌿" }))
  .try_get("/catalog/items", _ => {
    @web.Response::json([{ "title": "A🌿" }, { "title": "Oak" }])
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
  @openapi.named_mixed_operation_document(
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
}

///|
fn main {
  let artifact = fixture() catch { error => abort(error.to_string()) }
  println(artifact.stringify())
}
