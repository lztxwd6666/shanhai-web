///|
test "named contract routes document emits explicit header parameters" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("not inferred"))
    .name_route("readCatalog", @http.Get, "/catalog")
  let document = @openapi.named_contract_routes_document(
    app,
    [
      {
        name: "readCatalog",
        body: None,
        responses: [{ status: 200, description: "Catalog", }],
      },
    ],
    header_fields=Map([
      (
        "readCatalog",
        [
          { name: "X-Request-Id", kind: String, required: false, },
          { name: "X-Actor", kind: String, required: true, },
        ],
      ),
    ]),
    title="Header fixture",
    version="1",
  )
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) &&
    paths.get("/catalog") is Some(@json.Object(item)) &&
    item.get("get") is Some(@json.Object(operation)) &&
    operation.get("parameters") is Some(@json.Array(parameters)) &&
    parameters is [@json.Object(first), @json.Object(second)] &&
    first.get("name") is Some(@json.String("X-Request-Id")) &&
    first.get("in") is Some(@json.String("header")) &&
    first.get("required") is Some(@json.False) &&
    second.get("name") is Some(@json.String("X-Actor")) &&
    second.get("required") is Some(@json.True) &&
    second.get("schema") is Some(@json.Object(schema)) &&
    schema.get("type") is Some(@json.String("string")) else {
    abort("missing explicit header parameters")
  }
}

///|
test "header parameter declarations reject ambiguous or reserved names" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("not inferred"))
    .name_route("readCatalog", @http.Get, "/catalog")
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "readCatalog",
      body: None,
      responses: [{ status: 200, description: "Catalog", }],
    },
  ]
  let cases : Array[(Array[@validation.JsonField], String)] = [
    (
      [
        { name: "X-Token", kind: String, required: false, },
        { name: "x-token", kind: String, required: false, },
      ],
      "duplicate",
    ),
    ([{ name: "Authorization", kind: String, required: false, }], "reserved"),
    ([{ name: "Content-Type", kind: String, required: false, }], "reserved"),
    ([{ name: "X Space", kind: String, required: false, }], "invalid"),
    ([{ name: "X-Count", kind: Number, required: false, }], "kind"),
    ([{ name: " ", kind: String, required: false, }], "blank"),
  ]
  for (fields, kind) in cases {
    let rejected = try {
      ignore(
        @openapi.named_contract_routes_document(
          app,
          declarations,
          header_fields=Map([("readCatalog", fields)]),
          title="Header fixture",
          version="1",
        ),
      )
      false
    } catch {
      @openapi.NamedHeaderError::DuplicateParameter(_) => kind == "duplicate"
      @openapi.NamedHeaderError::ReservedName(_) => kind == "reserved"
      @openapi.NamedHeaderError::InvalidName(_) => kind == "invalid"
      @openapi.NamedHeaderError::UnsupportedKind(_) => kind == "kind"
      @openapi.NamedHeaderError::BlankParameterName => kind == "blank"
      _ => false
    }
    assert_true(rejected, msg=kind)
  }
}

///|
test "mixed document builder attaches headers and never invokes handlers" {
  let calls : Array[String] = []
  let app = @web.App::new()
    .try_get("/catalog", _ => {
      calls.push("handler")
      abort("OpenAPI generation must not invoke handlers")
    })
    .name_route("readCatalog", @http.Get, "/catalog")
  let document = @openapi.named_mixed_operation_document(
    app,
    [
      Static(
        Get(name="readCatalog", responses=[
          { status: 200, description: "Catalog", },
        ]),
      ),
    ],
    [],
    [],
    header_fields=Map([
      ("readCatalog", [{ name: "X-Trace", kind: String, required: true, }]),
    ]),
    title="Mixed header fixture",
    version="1",
  )
  assert_true(calls.is_empty())
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) &&
    paths.get("/catalog") is Some(@json.Object(item)) &&
    item.get("get") is Some(@json.Object(operation)) &&
    operation.get("parameters") is Some(@json.Array(parameters)) &&
    parameters is [@json.Object(header)] &&
    header.get("name") is Some(@json.String("X-Trace")) &&
    header.get("in") is Some(@json.String("header")) else {
    abort("missing mixed header parameter")
  }
  assert_true(calls.is_empty())
}
