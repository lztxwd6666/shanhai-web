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
      "schema": { "type": "string", "minLength": 1 },
    },
  ]
  assert_eq(@validation.json_at(["parameters"], operation), Some(parameters))
  let app = catalog_app(contract)
  let req = @testkit.TestRequest::new(@http.Patch, "/catalog/chair")
  assert_eq(req.with_json({ "title": "Oak" }).send(app).status(), 200)
  assert_eq(req.with_json({ "title": "O" }).send(app).status(), 422)
}

///|
async test "documented success response fields agree with the static and templated handlers" {
  let app = catalog_app(catalog_contract())
  let document = fixture()
  let payload : Json = { "title": "Oak" }
  let fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
  ]
  for
    (verb, path, template, verb_name, status) in [
      (@http.Post, "/catalog", "/catalog", "post", 201),
      (@http.Patch, "/catalog/chair", "/catalog/{item}", "patch", 200),
    ] {
    let response = @testkit.TestRequest::new(verb, path)
      .with_json(payload)
      .send(app)
    assert_eq(response.status(), status)
    assert_eq(response.json(), payload)
    assert_eq(
      @validation.json_at(
        [
          "paths",
          template,
          verb_name,
          "responses",
          status.to_string(),
          "content",
          "application/json",
          "schema",
        ],
        document,
      ),
      Some(@validation.json_object_schema(fields[:])),
    )
    assert_eq(
      @validation.json_at(
        ["paths", template, verb_name, "responses", "422", "content"],
        document,
      ),
      None,
    )
  }
}

///|
async test "catalog list returns JSON items described by the array response" {
  let contract = catalog_contract()
  let response = @testkit.TestRequest::new(@http.Get, "/catalog/items").send(
    catalog_app(contract),
  )
  assert_eq(response.status(), 200)
  let expected : Array[Json] = [{ "title": "A🌿" }, { "title": "Oak" }]
  assert_eq(response.json(), Json::array(expected))
  for item in expected {
    assert_eq(contract.validate(item).length(), 0)
  }
  let schema : Json = { "type": "array", "items": contract.schema() }
  assert_eq(
    @validation.json_at(
      [
        "paths", "/catalog/items", "get", "responses", "200", "content", "application/json",
        "schema",
      ],
      fixture(),
    ),
    Some(schema),
  )
}

///|
async test "catalog import handles optional nested details using its documented request descriptor" {
  let app = catalog_app(catalog_contract())
  let req = @testkit.TestRequest::new(@http.Post, "/catalog/import")
  let bodies : Array[Json] = [{}, { "details": { "edition": 2 } }]
  for body in bodies {
    let response = req.with_json(body).send(app)
    assert_eq(response.status(), 200)
    assert_eq(response.json(), body)
  }
  let rejected = req.with_json({ "details": { "edition": "second" } }).send(app)
  assert_eq(rejected.status(), 422)
  assert_eq(
    @validation.json_at(["errors", "0", "path"], rejected.json()),
    Some("/details/edition"),
  )
  let document = fixture()
  assert_eq(
    @validation.json_at(
      [
        "paths", "/catalog/import", "post", "requestBody", "content", "application/json",
        "schema",
      ],
      document,
    ),
    Some(@validation.json_object_property_schema(import_details())),
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/import", "post", "requestBody", "required"],
      document,
    ),
    Some(true),
  )
}

///|
async test "aggregated catalog resolves registered static and templated operations" {
  let document = aggregate_fixture()
  let contract = catalog_contract()
  let response = @testkit.TestRequest::new(@http.Patch, "/catalog/oak")
    .with_json({ "title": "Oak" })
    .send(catalog_app(contract))
  assert_eq(response.status(), 200)
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog", "post", "responses", "201", "description"],
      document,
    ),
    Some("Created"),
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "get", "operationId"],
      document,
    ),
    Some("readItem"),
  )
  let params : Json = [
    {
      "name": "item",
      "in": "path",
      "required": true,
      "schema": { "type": "string", "minLength": 1 },
    },
  ]
  assert_eq(
    @validation.json_at(
      ["paths", "/catalog/{item}", "patch", "parameters"],
      document,
    ),
    Some(params),
  )
  assert_eq(
    @validation.json_at(
      [
        "paths", "/catalog/{item}", "patch", "requestBody", "content", "application/json",
        "schema",
      ],
      document,
    ),
    Some(contract.schema()),
  )
  assert_eq(@validation.json_at(["paths", "/catalog/import"], document), None)
}
