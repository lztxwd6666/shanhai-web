///|
test "different methods use the first selected template's capture positions" {
  let get = "/shelves/{shelf}/{item}"
  let put = "/shelves/{item:\\d+}/{shelf:\\w+}"
  // Register PUT first but select GET first.
  let app = @web.App::new()
    .try_put(put, _ => @web.Response::no_content())
    .try_get(get, _ => @web.Response::no_content())
    .name_route("write", @http.Put, put)
    .name_route("read", @http.Get, get)
  let ok : Array[@openapi.ResponseDescription] = [
    { status: 200, description: "OK", },
  ]
  let read : @openapi.NamedRouteContract = {
    name: "read",
    body: None,
    responses: ok,
  }
  let write : @openapi.NamedRouteContract = {
    name: "write",
    body: None,
    responses: ok,
  }
  let doc = @openapi.named_route_document(
    app,
    [read, write],
    bodyless_operations=Set(["write"]),
    query_contracts=Map([
      (
        "write",
        @validation.JsonObjectContract::new([
          { name: "item", kind: String, required: true, },
        ]),
      ),
    ]),
    header_fields=Map([
      ("write", [{ name: "shelf", kind: String, required: false, }]),
    ]),
    title="Store",
    version="1",
  )
  let params : Json = [
    {
      "name": "shelf",
      "in": "path",
      "required": true,
      "schema": { "type": "string", "pattern": "^[0-9]+$" },
    },
    {
      "name": "item",
      "in": "path",
      "required": true,
      "schema": { "type": "string", "pattern": "^[A-Za-z0-9_]+$" },
    },
    {
      "name": "item",
      "in": "query",
      "required": true,
      "schema": { "type": "string" },
    },
    {
      "name": "shelf",
      "in": "header",
      "required": false,
      "schema": { "type": "string" },
    },
  ]
  assert_eq(
    @validation.json_at(["paths", get, "put", "parameters"], doc),
    Some(params),
  )
  assert_eq(
    @validation.json_at(["paths", "/shelves/{item}/{shelf}"], doc),
    None,
  )
  assert_eq(@openapi.audit_named_route_document(app, doc), [])
  let reverse = @openapi.named_route_document(
    app,
    [write, read],
    bodyless_operations=Set(["write"]),
    title="Store",
    version="1",
  )
  assert_eq(
    @validation.json_at(
      ["paths", "/shelves/{item}/{shelf}", "get", "parameters", "0", "name"],
      reverse,
    ),
    Some("item"),
  )
  assert_eq(@openapi.audit_named_route_document(app, reverse), [])
  let unanchored : Json = {
    "paths": {
      "/shelves/{left}/{right}": {
        "get": { "operationId": "read" },
        "put": { "operationId": "write" },
      },
    },
  }
  assert_eq(@openapi.audit_named_route_document(app, unanchored).length(), 4)
}

///|
test "same-method equivalent templates still conflict in the default aggregate" {
  let app = @web.App::new()
    .try_get("/shelves/{id}", _ => @web.Response::no_content())
    .try_get("/shelves/{slug}", _ => @web.Response::no_content())
    .name_route("one", @http.Get, "/shelves/{id}")
    .name_route("two", @http.Get, "/shelves/{slug}")
  let ok : Array[@openapi.ResponseDescription] = [
    { status: 200, description: "Shelf", },
  ]
  let problem = try
    @openapi.named_route_document(
      app,
      [
        { name: "one", body: None, responses: ok, },
        { name: "two", body: None, responses: ok, },
      ],
      title="Store",
      version="1",
    )
  catch {
    @openapi.NamedMixedDocumentError::EquivalentDynamicPaths(first, second) =>
      Some((first, second))
    e => raise e
  } noraise {
    _ => None
  }
  assert_eq(problem, Some(("/shelves/{id}", "/shelves/{slug}")))
}
