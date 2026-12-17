///|
test "one static GET documents literal ordered string keys and required flags" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .name_route("readCatalog", @http.Get, "/catalog")
  let fields : Array[@validation.JsonField] = [
    { name: "book/title", kind: String, required: true, },
    { name: "locale", kind: String, required: false, },
  ]
  let paths = @openapi.named_get_query_paths(app, "readCatalog", fields[:], [
    { status: 200, description: "Catalog", },
  ])
  let expected : @json.Json = {
    "/catalog": {
      "get": {
        "operationId": "readCatalog",
        "parameters": [
          {
            "name": "book/title",
            "in": "query",
            "required": true,
            "schema": { "type": "string" },
          },
          {
            "name": "locale",
            "in": "query",
            "required": false,
            "schema": { "type": "string" },
          },
        ],
        "responses": { "200": { "description": "Catalog" } },
      },
    },
  }
  assert_eq(paths, expected)
  let values : @json.Json = { "book/title": "Trees" }
  assert_eq(@validation.validate_json_object(values, fields[:]), [])
}

///|
test "static GET query rejects duplicate names and undeclared coercion" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .name_route("readCatalog", @http.Get, "/catalog")
  let responses : Array[@openapi.ResponseDescription] = [
    { status: 200, description: "Catalog", },
  ]
  let title : @validation.JsonField = {
    name: "title",
    kind: String,
    required: true,
  }
  let duplicate = try
    @openapi.named_get_query_paths(
      app,
      "readCatalog",
      [title, title],
      responses[:],
    )
  catch {
    @openapi.NamedQueryError::DuplicateParameter(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(duplicate, Some("title"))
  let kind = try
    @openapi.named_get_query_paths(
      app,
      "readCatalog",
      [{ name: "edition", kind: Number, required: true, }],
      responses[:],
    )
  catch {
    @openapi.NamedQueryError::UnsupportedKind(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(kind, Some("edition"))
}
