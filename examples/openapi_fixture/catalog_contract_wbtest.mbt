///|
async test "named OpenAPI POST and handler share the title contract" {
  let app = catalog_app(catalog_contract())
  let request = @testkit.TestRequest::new(@http.Post, "/catalog")
  let good : Json = { "title": "A🌿" }
  let accepted = request.with_json(good).send(app)
  assert_eq(accepted.status(), 201)
  assert_eq(accepted.json(), good)

  let bad : Json = { "title": "🌿" }
  let declined = request.with_json(bad).send(app)
  assert_eq(declined.status(), 422)
  assert_eq(declined.json(), {
    "schema_version": 1,
    "errors": [
      { "path": "/title", "code": "length", "args": { "min": 2, "max": 3 } },
    ],
  })
}

///|
async test "catalog merges the named PATCH with GET and keeps the body contract" {
  let output = fixture()
  let patch = ["paths", "/catalog/{item}", "patch"]
  guard @validation.json_at(patch, output) is Some(operation) else {
    fail("missing PATCH on the GET template")
  }
  assert_true(
    @validation.json_at(["paths", "/catalog/{item}", "get"], output) is Some(_),
  )
  let contract = catalog_contract()
  assert_eq(
    @validation.json_at(
      ["requestBody", "content", "application/json", "schema"],
      operation,
    ),
    Some(contract.schema()),
  )
  let parameters : Json = [
    {
      "name": "item",
      "in": "path",
      "required": true,
      "schema": { "type": "string" },
    },
  ]
  assert_eq(@validation.json_at(["parameters"], operation), Some(parameters))
  let app = catalog_app(contract)
  let req = @testkit.TestRequest::new(@http.Patch, "/catalog/chair")
  assert_eq(req.with_json({ "title": "Oak" }).send(app).status(), 200)
  assert_eq(req.with_json({ "title": "O" }).send(app).status(), 422)
}
