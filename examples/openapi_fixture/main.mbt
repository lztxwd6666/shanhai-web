///|
fn fixture() -> String raise {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("not invoked"))
    .try_post("/catalog", _ => @web.Response::text("not invoked"))
    .name_route("readCatalog", @http.Get, "/catalog")
    .name_route("addItem", @http.Post, "/catalog")
  let contract = @validation.JsonObjectContract::new(
    [{ name: "title", kind: String, required: true, }],
    lengths=Map([("title", @validation.JsonStringLength::new(min=2, max=3))]),
  )
  let good : Json = { "title": "A🌿" }
  let bad : Json = { "title": "🌿" }
  assert_true(contract.validate(good).is_empty())
  assert_true(contract.validate(bad).length() == 1)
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
        responses: [{ status: 201, description: "Created", }],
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
