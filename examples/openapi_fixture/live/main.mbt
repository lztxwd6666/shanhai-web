///|
async fn main {
  let note_lengths = Map([
    ("note", @validation.JsonStringLength::new(min=2, max=3)),
  ])
  let contributor = @validation.JsonObjectContract::new(
    [
      { name: "name", kind: String, required: true, },
      { name: "role", kind: String, required: false, },
    ],
    rules=Map([
      (
        "role",
        @validation.JsonFieldRule::String(
          @validation.JsonStringRule::new(one_of=["editor", "author"]),
        ),
      ),
    ]),
  ).closed()
  let catalog_rules = Map([
    (
      "contributors",
      @validation.JsonFieldRule::Array(
        @validation.JsonArrayRule::new(
          min=1,
          max=2,
          items=@validation.JsonFieldRule::Object(contributor),
        ),
      ),
    ),
    (
      "state",
      @validation.JsonFieldRule::String(
        @validation.JsonStringRule::new(one_of=["draft", "published"]),
      ),
    ),
    (
      "priority",
      @validation.JsonFieldRule::Integer(
        @validation.JsonNumberRule::new(min=1.0, max=5.0, integer=true),
      ),
    ),
    (
      "tags",
      @validation.JsonFieldRule::Array(
        @validation.JsonArrayRule::new(
          min=1,
          max=2,
          items=@validation.JsonFieldRule::Kind(String),
        ),
      ),
    ),
    (
      "groups",
      @validation.JsonFieldRule::Array(
        @validation.JsonArrayRule::new(
          min=1,
          max=2,
          items=@validation.JsonFieldRule::Kind(Array),
        ),
      ),
    ),
  ])
  let contract = @validation.JsonObjectContract::new(
    [
      { name: "title", kind: String, required: true, },
      { name: "note", kind: String, required: false, },
      { name: "state", kind: String, required: false, },
      { name: "priority", kind: Number, required: false, },
      { name: "tags", kind: Array, required: false, },
      { name: "groups", kind: Array, required: false, },
      { name: "contributors", kind: Array, required: false, },
    ],
    lengths=note_lengths,
    rules=catalog_rules,
  ).closed()
  let patch_contract = @validation.JsonObjectContract::new(
    [
      { name: "title", kind: String, required: false, },
      { name: "note", kind: String, required: false, },
      { name: "state", kind: String, required: false, },
      { name: "priority", kind: Number, required: false, },
      { name: "tags", kind: Array, required: false, },
      { name: "groups", kind: Array, required: false, },
      { name: "contributors", kind: Array, required: false, },
    ],
    lengths=note_lengths,
    rules=catalog_rules,
  ).closed()
  let locale : @validation.JsonField = {
    name: "locale",
    kind: String,
    required: true,
  }
  let lookup_query = @validation.JsonObjectContract::new(
    [locale],
    lengths=Map([("locale", @validation.JsonStringLength::new(min=1))]),
  )
  let actor_header : @validation.JsonField = {
    name: "X-Catalog-Actor",
    kind: String,
    required: false,
  }
  let actor_contract = @validation.JsonObjectContract::new(
    [actor_header],
    lengths=Map([
      (actor_header.name, @validation.JsonStringLength::new(min=2, max=24)),
    ]),
  )
  let lookup_contract = @validation.JsonObjectContract::new(
    [
      { name: "item", kind: String, required: true, },
      locale,
      { name: "actor", kind: String, required: false, },
      { name: "title", kind: String, required: true, },
      { name: "note", kind: String, required: false, },
      { name: "state", kind: String, required: false, },
      { name: "priority", kind: Number, required: false, },
      { name: "tags", kind: Array, required: false, },
      { name: "groups", kind: Array, required: false, },
      { name: "contributors", kind: Array, required: false, },
    ],
    lengths=note_lengths,
    rules=catalog_rules,
  )
  let collection_item_contract = @validation.JsonObjectContract::new(
    [
      { name: "item", kind: String, required: true, },
      { name: "title", kind: String, required: true, },
      { name: "note", kind: String, required: false, },
      { name: "state", kind: String, required: false, },
      { name: "priority", kind: Number, required: false, },
      { name: "tags", kind: Array, required: false, },
      { name: "groups", kind: Array, required: false, },
      { name: "contributors", kind: Array, required: false, },
    ],
    lengths=note_lengths,
    rules=catalog_rules,
  )
  let patch_query = @validation.JsonObjectContract::new(
    [{ name: "mode", kind: String, required: false, }],
    rules=Map([
      (
        "mode",
        @validation.JsonFieldRule::String(
          @validation.JsonStringRule::new(one_of=["validate"]),
        ),
      ),
    ]),
  )
  let catalog_items : Map[String, Json] = Map([("oak", { "title": "Oak" })])
  let next_item = Ref(1)
  let lookup_app = @web.App::new()
    .try_get("/catal%6Fg/{item}", req => {
      let query : Json = match req.query().get(locale.name) {
        Some(value) => { "locale": value }
        _ => {}
      }
      let actor = req.header(actor_header.name)
      let header_values : Map[String, Json] = Map([])
      if actor is Some(value) {
        header_values.set(actor_header.name, @json.Json::string(value))
      }
      let issues = lookup_query.validate(query)
      issues.append(
        actor_contract.validate(@json.Json::object(header_values))[:],
      )
      if issues.is_empty() {
        let item = req.param("item").unwrap_or("")
        guard catalog_items.get(item) is Some(@json.Object(entry)) else {
          return @web.Response::text("Item not found").status(404)
        }
        let value = req.query().get(locale.name).unwrap_or("")
        let body = Map([
          ("item", @json.Json::string(item)),
          ("locale", @json.Json::string(value)),
        ])
        copy_catalog_fields(entry, body)
        if actor is Some(value) {
          body.set("actor", @json.Json::string(value))
        }
        catalog_reply(@json.Json::object(body), lookup_contract, 200)
      } else {
        @web.Response::json(@validation.errors_to_json(issues)).status(422)
      }
    })
    .name_route("lookup", @http.Get, "/catal%6Fg/{item}")
  let app = lookup_app
    .try_get("/catalog", _ => {
      catalog_list(catalog_items, collection_item_contract)
    })
    .name_route("listItems", @http.Get, "/catalog")
    .try_post("/catalog", req => {
      let item = "item-" + next_item.val.to_string()
      let location = lookup_app.url_for("lookup", params=Map([("item", item)]))
      catalog_write(req, contract, 201, location~, record=body => {
        catalog_items.set(item, body)
        next_item.val += 1
        body
      })
    })
    .try_route(@http.Head, "/catalog/{item}", req => {
      let item = req.param("item").unwrap_or("")
      if catalog_items.contains(item) {
        @web.Response::text("queued").status(202)
      } else {
        @web.Response::text("Item not found").status(404)
      }
    })
    .try_delete("/catalog/{item}", req => {
      let item = req.param("item").unwrap_or("")
      if catalog_items.contains(item) {
        catalog_items.remove(item)
        @web.Response::no_content()
      } else {
        @web.Response::text("Item not found").status(404)
      }
    })
    .try_patch("/catalog/{item}", req => {
      let item = req.param("item").unwrap_or("")
      guard catalog_items.get(item) is Some(@json.Object(stored)) else {
        return @web.Response::text("Item not found").status(404)
      }
      let mode = req.query().get("mode")
      let query : Json = match mode {
        Some(value) => { "mode": value }
        None => {}
      }
      let issues = patch_query.validate(query)
      if !issues.is_empty() {
        return @web.Response::json(@validation.errors_to_json(issues)).status(
          422,
        )
      }
      catalog_write(req, patch_contract, 200, record=body => {
        let updated = apply_catalog_patch(stored, body)
        if mode is None {
          catalog_items.set(item, updated)
        }
        updated
      })
    })
    .try_put("/catalog/{item}", req => {
      let item = req.param("item").unwrap_or("")
      guard catalog_items.contains(item) else {
        return @web.Response::text("Item not found").status(404)
      }
      catalog_write(req, contract, 200, record=body => {
        catalog_items.set(item, body)
        body
      })
    })
    .name_route("replaceItem", @http.Put, "/catalog/{item}")
    .name_route("create", @http.Post, "/catalog")
    .name_route("headItem", @http.Head, "/catalog/{item}")
    .name_route("deleteItem", @http.Delete, "/catalog/{item}")
    .name_route("update", @http.Patch, "/catalog/{item}")
  let document = catalog_document(
    app, contract, patch_contract, lookup_contract, collection_item_contract, lookup_query,
    actor_contract, patch_query,
  )
  let args = @env.args()
  if args.length() == 2 && args[1] == "serve" {
    let pack = @resource.Pack::new([
      @resource.Entry::new(
        "openapi.json",
        "application/json",
        @utf8.encode(document.stringify()),
      ),
    ])
    let app = app.try_get("/openapi.json", @resource.pack_handler(pack))
    let config = @server.Config::from_env(base=@server.Config::new())
    @server.run_with(app, config=@server.Config::new(port=config.port))
  } else {
    println(document.stringify())
  }
}

///|
fn catalog_document(
  app : @web.App,
  contract : @validation.JsonObjectContract,
  patch_contract : @validation.JsonObjectContract,
  lookup_contract : @validation.JsonObjectContract,
  collection_item_contract : @validation.JsonObjectContract,
  lookup_query : @validation.JsonObjectContract,
  actor_contract : @validation.JsonObjectContract,
  patch_query : @validation.JsonObjectContract,
) -> Json raise {
  let write_statuses : (Int32, String) -> Array[@openapi.ResponseDescription] = (
    code : Int32,
    description : String,
  ) => {
    [
      { status: code, description, },
      { status: 400, description: "Invalid JSON body", },
      { status: 415, description: "Unsupported media type", },
      { status: 422, description: "Validation failed", },
    ]
  }
  let update_statuses = write_statuses(
    200, "Updated, or prospective item when mode=validate",
  )
  update_statuses.push({ status: 404, description: "Item not found", })
  let replace_statuses = write_statuses(200, "Replaced")
  replace_statuses.push({ status: 404, description: "Item not found", })
  let document = @openapi.named_contract_routes_document(
    app,
    [
      {
        name: "listItems",
        body: None,
        responses: [{ status: 200, description: "Items ordered by item ID", }],
      },
      {
        name: "create",
        body: Some((contract, true)),
        responses: write_statuses(
          201, "Created; Location identifies the new item path",
        ),
      },
      {
        name: "lookup",
        body: None,
        responses: [
          { status: 200, description: "Lookup", },
          { status: 404, description: "Item not found", },
          { status: 422, description: "Validation failed", },
        ],
      },
      {
        name: "headItem",
        body: None,
        responses: [
          { status: 202, description: "Lookup queued", },
          { status: 404, description: "Item not found", },
        ],
      },
      {
        name: "deleteItem",
        body: None,
        responses: [
          { status: 204, description: "Item deleted", },
          { status: 404, description: "Item not found", },
        ],
      },
      {
        name: "update",
        body: Some((patch_contract, true)),
        responses: update_statuses,
      },
      {
        name: "replaceItem",
        body: Some((contract, true)),
        responses: replace_statuses,
      },
    ],
    response_contracts=Map([
      ("create", Map([(201, contract)])),
      ("lookup", Map([(200, lookup_contract)])),
      ("update", Map([(200, contract)])),
      ("replaceItem", Map([(200, contract)])),
    ]),
    query_contracts=Map([("lookup", lookup_query), ("update", patch_query)]),
    header_contracts=Map([("lookup", actor_contract)]),
    title="Live catalog",
    version="1",
  )
  declare_creation_location(document)
  declare_delete_link(document)
  declare_collection_items(document, collection_item_contract)
  declare_validation_errors(document)
  declare_not_found_content(document)
  declare_write_error_content(document)
  require_named_operations(app, document)
  document
}

///|
fn copy_catalog_fields(
  entry : Map[String, Json],
  fields : Map[String, Json],
) -> Unit {
  for
    name in [
      "title", "note", "state", "priority", "tags", "groups", "contributors",
    ] {
    if entry.get(name) is Some(value) {
      fields.set(name, value)
    }
  }
}

///|
fn catalog_list(
  state : Map[String, Json],
  contract : @validation.JsonObjectContract,
) -> @web.Response {
  let keys = state.keys().collect()
  keys.sort_by((left, right) => left.lexical_compare(right))
  let items : Array[Json] = []
  for key in keys {
    guard state.get(key) is Some(@json.Object(entry)) else {
      return @web.Response::text("Catalog response did not match its contract").status(
        500,
      )
    }
    let fields = Map([("item", @json.Json::string(key))])
    copy_catalog_fields(entry, fields)
    let item = @json.Json::object(fields)
    guard contract.validate(item).is_empty() else {
      return @web.Response::text("Catalog response did not match its contract").status(
        500,
      )
    }
    items.push(item)
  }
  @web.Response::json(@json.Json::array(items))
}

///|
fn declare_collection_items(
  document : Json,
  item_contract : @validation.JsonObjectContract,
) -> Unit raise {
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) &&
    paths.get("/catalog") is Some(@json.Object(catalog)) &&
    catalog.get("get") is Some(@json.Object(list)) &&
    list.get("responses") is Some(@json.Object(responses)) &&
    responses.get("200") is Some(@json.Object(ok)) &&
    !ok.contains("content") else {
    abort("expected GET /catalog 200 without declared content")
  }
  ok.set("content", {
    "application/json": {
      "schema": { "type": "array", "items": item_contract.schema() },
    },
  })
}

///|
/// The explicit HEAD route uses the same status but never sends a body.
fn declare_not_found_content(document : Json) -> Unit {
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) &&
    paths.get("/catalog/{item}") is Some(@json.Object(item)) else {
    abort("expected catalog item path")
  }
  let content : Json = { "text/plain": { "schema": { "type": "string" } } }
  for verb in ["get", "patch", "put", "delete"] {
    guard item.get(verb) is Some(@json.Object(operation)) &&
      operation.get("responses") is Some(@json.Object(responses)) &&
      responses.get("404") is Some(@json.Object(missing)) &&
      !missing.contains("content") else {
      abort("expected declared 404 without content: " + verb)
    }
    missing.set("content", content)
  }
}

///|
/// Describe plain-text decoding and media errors from the three JSON write routes.
fn declare_write_error_content(document : Json) -> Unit {
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) else {
    abort("expected catalog paths")
  }
  let content : Json = { "text/plain": { "schema": { "type": "string" } } }
  for
    (path, verb) in [
      ("/catalog", "post"),
      ("/catalog/{item}", "patch"),
      ("/catalog/{item}", "put"),
    ] {
    guard paths.get(path) is Some(@json.Object(item)) &&
      item.get(verb) is Some(@json.Object(operation)) &&
      operation.get("responses") is Some(@json.Object(responses)) else {
      abort("expected write responses: " + verb + " " + path)
    }
    for status in ["400", "415"] {
      guard responses.get(status) is Some(@json.Object(rejected)) &&
        !rejected.contains("content") else {
        abort(
          "expected declared " +
          status +
          " without content: " +
          verb +
          " " +
          path,
        )
      }
      rejected.set("content", content)
    }
  }
}

///|
/// Attach the versioned validation envelope to the explicitly declared 422s.
fn declare_validation_errors(document : Json) -> Unit raise {
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) else {
    abort("live OpenAPI document has no Paths object")
  }
  let items = @validation.json_object_array_schema([
    { name: "path", kind: String, required: true, },
    { name: "code", kind: String, required: true, },
    { name: "args", kind: Object, required: true, },
    { name: "message", kind: String, required: false, },
  ])
  let content : Json = {
    "application/json": {
      "schema": {
        "type": "object",
        "required": ["schema_version", "errors"],
        "properties": {
          "schema_version": { "type": "integer", "enum": [1] },
          "errors": items,
        },
      },
    },
  }
  for
    (path, verb) in [
      ("/catalog", "post"),
      ("/catalog/{item}", "get"),
      ("/catalog/{item}", "patch"),
      ("/catalog/{item}", "put"),
    ] {
    guard paths.get(path) is Some(@json.Object(item)) &&
      item.get(verb) is Some(@json.Object(operation)) &&
      operation.get("responses") is Some(@json.Object(responses)) &&
      responses.get("422") is Some(@json.Object(rejected)) &&
      !rejected.contains("content") else {
      abort(
        "expected declared validation response without content: " +
        verb +
        " " +
        path,
      )
    }
    rejected.set("content", content)
  }
}

///|
/// Add this application's response header without changing generated body schemas.
fn declare_creation_location(document : Json) -> Unit {
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) &&
    paths.get("/catalog") is Some(@json.Object(catalog)) &&
    catalog.get("post") is Some(@json.Object(create)) &&
    create.get("responses") is Some(@json.Object(responses)) &&
    responses.get("201") is Some(@json.Object(created)) &&
    !created.contains("headers") else {
    abort("expected POST /catalog 201 response without declared headers")
  }
  created.set("headers", {
    "Location": {
      "description": "Relative path of the created catalog item",
      "schema": { "type": "string", "format": "uri-reference" },
    },
  })
}

///|
/// Let clients refresh the collection after the bodyless DELETE.
fn declare_delete_link(document : Json) -> Unit {
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) &&
    paths.get("/catalog/{item}") is Some(@json.Object(item)) &&
    item.get("delete") is Some(@json.Object(operation)) &&
    operation.get("responses") is Some(@json.Object(responses)) &&
    responses.get("204") is Some(@json.Object(removed)) &&
    !removed.contains("links") else {
    abort("expected DELETE /catalog/{item} 204 without links")
  }
  removed.set("links", {
    "listRemainingItems": {
      "operationId": "listItems",
      "description": "Read the catalog after deletion",
    },
  })
}

///|
fn require_named_operations(app : @web.App, document : Json) -> Unit raise {
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) else {
    abort("live OpenAPI document has no Paths object")
  }
  let expected : Array[(String, String, String)] = []
  for entry in app.named_routes() {
    let (name, route) = entry
    let canonical = StringBuilder()
    for segment in @router.Pattern::compile(route.pattern).segments() {
      canonical.write_char('/')
      match segment {
        @router.Segment::Static(literal) => canonical.write_string(literal)
        @router.Segment::Dynamic(capture) => {
          canonical.write_char('{')
          canonical.write_string(capture)
          canonical.write_char('}')
        }
        @router.Segment::Constrained(capture, _) => {
          canonical.write_char('{')
          canonical.write_string(capture)
          canonical.write_char('}')
        }
        @router.Segment::CatchAll(_) =>
          abort("live OpenAPI fixture does not document catch-alls")
      }
    }
    expected.push((name, route.verb.to_lower(), canonical.to_string()))
  }
  let actual : Array[(String, String, String)] = []
  for path, item in paths {
    guard item is @json.Object(operations) else {
      abort("live OpenAPI Path Item is not an object")
    }
    for verb, operation in operations {
      guard operation is @json.Object(fields) &&
        fields.get("operationId") is Some(@json.String(name)) else {
        abort("live OpenAPI operation has no operationId")
      }
      actual.push((name, verb, path))
    }
  }
  actual.sort_by((left, right) => left.0.lexical_compare(right.0))
  guard actual == expected else {
    abort(
      "live OpenAPI operation IDs, methods, and paths do not match named App routes",
    )
  }
}

///|
fn catalog_write(
  req : @web.Request,
  contract : @validation.JsonObjectContract,
  status : Int32,
  record? : (Json) -> Json,
  location? : String,
) -> @web.Response raise {
  let content_type = req.header("Content-Type").unwrap_or("")
  let media = content_type.split(";").next().unwrap_or("").trim()
  guard @http.ascii_eq_ignore_case(media, "application/json") else {
    return @web.Response::text("Expected application/json").status(415)
  }
  let body = req.json_value_with_number_repr()
  let issues = contract.validate(body)
  if issues.is_empty() {
    let output = match record {
      Some(write) => write(body)
      None => body
    }
    let response = @web.Response::json(output).status(status)
    match location {
      Some(path) => response.header("Location", path)
      None => response
    }
  } else {
    @web.Response::json(@validation.errors_to_json(issues)).status(422)
  }
}

///|
fn apply_catalog_patch(stored : Map[String, Json], patch : Json) -> Json {
  let updated = stored.copy()
  if patch is @json.Object(fields) {
    copy_catalog_fields(fields, updated)
  }
  @json.Json::object(updated)
}

///|
fn catalog_reply(
  body : Json,
  contract : @validation.JsonObjectContract,
  status : Int32,
) -> @web.Response {
  // An unexpected output is a service-side issue, not a request violation.
  if contract.validate(body).is_empty() {
    @web.Response::json(body).status(status)
  } else {
    @web.Response::text("Catalog response did not match its contract").status(
      500,
    )
  }
}
