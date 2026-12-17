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
  .try_post("/catalog", req => {
    let body : Json = req.json()
    let issues = contract.validate(body)
    if issues.is_empty() {
      @web.Response::json(body).status(201)
    } else {
      @web.Response::json(@validation.errors_to_json(issues)).status(422)
    }
  })
  .name_route("readCatalog", @http.Get, "/catalog")
  .name_route("addItem", @http.Post, "/catalog")
}

///|
fn fixture() -> String raise {
  let contract = catalog_contract()
  let app = catalog_app(contract)
  @openapi.named_operation_document_with_contracts(
    app,
    [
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
    title="Catalog fixture",
    version="1",
  ).stringify()
}

///|
fn main {
  let artifact = fixture() catch { error => abort(error.to_string()) }
  println(artifact)
}
