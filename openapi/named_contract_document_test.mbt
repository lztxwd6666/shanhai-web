///|
test "a named contract operation shares exact body constraints with explicit validation" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("readCatalog", @http.Get, "/catalog")
    .name_route("addItem", @http.Post, "/catalog")
  let contract = @validation.JsonObjectContract::new(
    [{ name: "title", kind: String, required: true, }],
    lengths=Map([("title", @validation.JsonStringLength::new(min=2))]),
  )
  let document = @openapi.named_operation_document_with_contracts(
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
        body_required: false,
        responses: [{ status: 201, description: "Created", }],
      },
    ],
    title="Catalog",
    version="1",
  )
  let schema = @validation.json_at(
    [
      "paths", "/catalog", "post", "requestBody", "content", "application/json",
      "schema",
    ],
    document,
  )
  assert_eq(schema, Some(contract.schema()))
  let expected : @json.Json = 2
  assert_eq(
    @validation.json_at(["properties", "title", "minLength"], schema.unwrap()),
    Some(expected),
  )
  assert_eq(
    @validation.json_at(["paths", "/catalog", "get", "requestBody"], document),
    None,
  )
  assert_true(
    @validation.json_at(
      ["paths", "/catalog", "get", "responses", "200"],
      document,
    )
    is Some(_),
  )
  let short : @json.Json = { "title": "🌿" }
  assert_eq(contract.validate(short).map(issue => (issue.path, issue.code)), [
    (["title"], "length"),
  ])
}

///|
test "contract document shares operation identity checks across entry lists" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog")
  let contract = @validation.JsonObjectContract::new([])
  let responses : Array[@openapi.ResponseDescription] = [
    { status: 201, description: "Created", },
  ]
  let rejected = try
    @openapi.named_operation_document_with_contracts(
      app,
      [
        Static(
          JsonBody({
            body: { name: "addItem", fields: [], body_required: true, },
            responses,
          }),
        ),
      ],
      [{ name: "addItem", body: contract, body_required: true, responses, }],
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedPathsError::DuplicateOperationId(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("addItem"))
}
