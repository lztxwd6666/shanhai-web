///|
test "named body fragment uses explicit body and field requirements" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog")
  assert_eq(
    app.named_route("addItem"),
    Some(@web.NamedRouteInfo::{ verb: "POST", pattern: "/catalog", }),
  )
  let fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
  ]
  let output = @openapi.named_json_body_fragment(
    app,
    "addItem",
    fields[:],
    body_required=false,
  )
  let expected : @json.Json = {
    "operationId": "addItem",
    "requestBody": {
      "required": false,
      "content": {
        "application/json": {
          "schema": {
            "type": "object",
            "properties": { "title": { "type": "string" } },
            "required": ["title"],
          },
        },
      },
    },
  }
  assert_eq(output, expected)
}

///|
test "named body fragment rejects unknown and ambiguous bindings" {
  let preview : &@web.Guard = @web.HeaderGuard::new(
    "X-Catalog-Edition",
    value="preview",
  )
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("preview"), guards=[preview])
    .try_post("/catalog", _ => @web.Response::text("standard"))
    .name_route("addItem", @http.Post, "/catalog")
  assert_eq(
    app.named_route("addItem"),
    Some(@web.NamedRouteInfo::{ verb: "POST", pattern: "/catalog", }),
  )
  let unknown = try
    @openapi.named_json_body_fragment(app, "missing", [], body_required=false)
  catch {
    @openapi.NamedOperationError::UnknownRouteName(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  let ambiguous = try
    @openapi.named_json_body_fragment(app, "addItem", [], body_required=false)
  catch {
    @openapi.NamedOperationError::AmbiguousRouteName(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(unknown, Some("missing"))
  assert_eq(ambiguous, Some("addItem"))
}
