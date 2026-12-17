///|
test "explicit JSON operations share one canonical static path" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .try_patch("/%63atalog", _ => @web.Response::text("edited"))
    .name_route("addItem", @http.Post, "/catalog")
    .name_route("editItem", @http.Patch, "/%63atalog")
  let fields : Array[@validation.JsonField] = [
    { name: "name", kind: String, required: true, },
  ]
  let declarations : Array[@openapi.NamedJsonBody] = [
    { name: "addItem", fields, body_required: true, },
    { name: "editItem", fields, body_required: false, },
  ]
  let paths = @openapi.named_json_body_paths(app, declarations[:])
  let post = @openapi.named_json_body_fragment(
    app,
    "addItem",
    fields[:],
    body_required=true,
  )
  let patch = @openapi.named_json_body_fragment(
    app,
    "editItem",
    fields[:],
    body_required=false,
  )
  let expected : @json.Json = { "/catalog": { "post": post, "patch": patch } }
  assert_eq(paths, expected)
}

///|
test "alias names cannot overwrite a path verb operation" {
  let app = @web.App::new()
    .try_post("/catalog", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog")
    .name_route("alsoAdd", @http.Post, "/catalog")
  let declarations : Array[@openapi.NamedJsonBody] = [
    { name: "addItem", fields: [], body_required: true, },
    { name: "alsoAdd", fields: [], body_required: false, },
  ]
  let rejected = try
    @openapi.named_json_body_paths(app, declarations[:])
  catch {
    @openapi.NamedPathsError::DuplicatePathMethod(path~, verb~) =>
      Some((path, verb))
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some(("/catalog", "post")))
}

///|
test "dynamic patterns are explicitly deferred" {
  let app = @web.App::new()
    .try_post("/catalog/{item}", _ => @web.Response::text("added"))
    .name_route("addItem", @http.Post, "/catalog/{item}")
  let rejected = try
    @openapi.named_json_body_paths(app, [
      { name: "addItem", fields: [], body_required: true, },
    ])
  catch {
    @openapi.NamedPathsError::UnsupportedPattern(pattern) => Some(pattern)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("/catalog/{item}"))
}
