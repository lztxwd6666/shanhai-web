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
