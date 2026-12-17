///|
test "one document composes GET query and response contracts with a JSON POST" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("not inferred"))
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("readCatalog", @http.Get, "/catalog")
    .name_route("addItem", @http.Post, "/catalog")
  let query : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
  ]
  let fields : Array[@validation.JsonField] = [
    { name: "edition", kind: Number, required: true, },
  ]
  let ok : @openapi.ResponseDescription = {
    status: 200,
    description: "Catalog",
  }
  let responses : Array[@openapi.JsonResponseDescription] = [
    { response: ok, fields: Some(fields), },
  ]
  let post : @openapi.NamedJsonOperation = {
    body: { name: "addItem", fields: [], body_required: true, },
    responses: [{ status: 201, description: "Created", }],
  }
  let document = @openapi.named_operation_document(
    app,
    [
      GetWithMetadata(name="readCatalog", query~, responses~),
      Static(JsonBody(post)),
    ],
    title="Catalog",
    version="1",
  )
  let query_only = @openapi.named_get_query_paths(
    app,
    "readCatalog",
    query[:],
    [ok],
  )
  let response_only = @openapi.named_get_json_response_paths(
    app,
    "readCatalog",
    responses[:],
  )
  let static_only = @openapi.named_static_operation_document(
    app,
    [JsonBody(post)],
    title="Catalog",
    version="1",
  )
  assert_eq(
    @validation.json_at(["paths", "/catalog", "get", "parameters"], document),
    @validation.json_at(["/catalog", "get", "parameters"], query_only),
  )
  assert_eq(
    @validation.json_at(["paths", "/catalog", "get", "responses"], document),
    @validation.json_at(["/catalog", "get", "responses"], response_only),
  )
  assert_eq(
    @validation.json_at(["paths", "/catalog", "get", "requestBody"], document),
    None,
  )
  assert_eq(
    @validation.json_at(["paths", "/catalog", "post"], document),
    @validation.json_at(["paths", "/catalog", "post"], static_only),
  )
}

///|
test "document variants continue to share duplicate operation identity checks" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("not inferred"))
    .name_route("readCatalog", @http.Get, "/catalog")
  let ok : @openapi.ResponseDescription = {
    status: 200,
    description: "Catalog",
  }
  let rejected = try
    @openapi.named_operation_document(
      app,
      [
        Static(Get(name="readCatalog", responses=[ok])),
        GetWithMetadata(name="readCatalog", query=[], responses=[
          { response: ok, fields: None, },
        ]),
      ],
      title="Catalog",
      version="1",
    )
  catch {
    @openapi.NamedPathsError::DuplicateOperationId(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("readCatalog"))
}
