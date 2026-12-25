///|
// Small, explicit example limits enable ordinary boundary verification.
let catalog_body_limit : Int64 = 4096L

///|
let catalog_json_limit : Int64 = 2048L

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
        // Deliberate overlap simulates merging option lists.
        @validation.JsonStringRule::new(one_of=["draft", "published", "draft"]),
      ),
    ),
    (
      "priority",
      @validation.JsonFieldRule::Integer(
        @validation.JsonNumberRule::new(min=1.0, max=5.0),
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
    nullable_strings=["note"],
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
  let list_query = @validation.JsonObjectContract::new(
    [{ name: "title", kind: Array, required: false, }],
    rules=Map([
      (
        "title",
        @validation.JsonFieldRule::Array(
          @validation.JsonArrayRule::new(
            min=1,
            max=3,
            items=@validation.JsonFieldRule::Kind(String),
          ),
        ),
      ),
    ]),
  )
  let actor_header : @validation.JsonField = {
    name: catalog_actor_header,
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
  let form_contract = @validation.JsonObjectContract::new(
    [
      { name: "title", kind: String, required: true, },
      { name: "tags", kind: Array, required: true, },
    ],
    lengths=Map([("title", @validation.JsonStringLength::new(min=1))]),
    rules=Map([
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
    ]),
  ).closed()
  let batch_rule = @validation.JsonFieldRule::Array(
    @validation.JsonArrayRule::new(
      min=1,
      max=4,
      items=@validation.JsonFieldRule::Object(contract),
    ),
  )
  let catalog_items : Map[String, Json] = Map([("oak", { "title": "Oak" })])
  let next_item = Ref(1)
  let lookup_app = @web.App::new()
    .try_get(
      "/catal%6Fg/{item}",
      req => {
        let query = req.query()
        let (_, issues) = lookup_query.validate_form_pairs(query.pairs()[:])
        let actor = req.header(actor_header.name)
        let header_values : Map[String, Json] = Map([])
        if actor is Some(value) {
          header_values.set(actor_header.name, @json.Json::string(value))
        }
        issues.append(
          actor_contract.validate(@json.Json::object(header_values))[:],
        )
        if issues.is_empty() {
          let item = req.param("item").unwrap_or("")
          guard catalog_items.get(item) is Some(@json.Object(entry)) else {
            return @web.Response::text("Item not found").status(404)
          }
          let value = query.get(locale.name).unwrap_or("")
          let body = Map([
            ("item", @json.Json::string(item)),
            ("locale", @json.Json::string(value)),
          ])
          copy_catalog_fields(entry, body)
          if !query.get_all("include_note").is_empty() {
            let include_note : Bool = req.query_typed("include_note")
            if !include_note {
              body.remove("note")
            }
          }
          if actor is Some(value) {
            body.set("actor", @json.Json::string(value))
          }
          catalog_lookup_representation(
            req,
            @json.Json::object(body),
            lookup_contract,
          )
        } else {
          @web.Response::json(@validation.errors_to_json(issues)).status(422)
        }
      },
      layers=[
        @web.Layer::new("catalog-display-vary", (req, next) => {
          // Actor validation happens before media selection, including errors.
          next.call_or_error(req).vary(catalog_actor_header)
        }),
      ],
    )
    .name_route("lookup", @http.Get, "/catal%6Fg/{item}")
  let app = lookup_app
    .try_get("/catalog", req => {
      let values = req.validate_query(list_query)
      let titles : Array[String] = []
      if @validation.json_at(["title"], values) is Some(@json.Array(items)) {
        for item in items {
          if item is @json.String(title) {
            titles.push(title)
          }
        }
      }
      catalog_list(catalog_items, collection_item_contract, titles~)
    })
    .name_route("listItems", @http.Get, "/catalog")
    .name_route("catalogIndex", @http.Get, "/catalog")
    .try_route(@http.Options, "/catalog", _ => catalog_capabilities())
    .name_route("catalogCapabilities", @http.Options, "/catalog")
    .try_post(
      "/catalog",
      req => {
        let item = "item-" + next_item.val.to_string()
        let location = lookup_app.url_for(
          "lookup",
          params=Map([("item", item)]),
        )
        catalog_write(req, contract, 201, location~, record=body => {
          catalog_items.set(item, body)
          next_item.val += 1
          body
        })
      },
      body_limit=catalog_body_limit,
      json_limit=catalog_json_limit,
    )
    .try_post(
      "/catalog/form/create",
      req => {
        let item = req.validate_form(form_contract)
        let id = "item-" + next_item.val.to_string()
        catalog_items.set(id, item)
        next_item.val += 1
        @web.Response::json(item).status(201)
      },
      body_limit=catalog_body_limit,
    )
    .name_route("createForm", @http.Post, "/catalog/form/create")
    .try_post(
      "/catalog/batch/import",
      req => {
        let body = req.validate_json_rule_stream(
          batch_rule,
          require_content_type=true,
        ) catch {
          @web.HttpError::Status(code=415, ..) =>
            return @web.Response::text("Expected application/json").status(415)
          error => raise error
        }
        guard body is @json.Array(items) else {
          abort("expected validated array")
        }
        for item in items {
          let id = "item-" + next_item.val.to_string()
          catalog_items.set(id, item)
          next_item.val += 1
        }
        @web.Response::text("Created " + items.length().to_string() + " items").status(
          201,
        )
      },
      streaming=true,
      body_limit=catalog_body_limit,
      json_limit=catalog_json_limit,
    )
    .name_route("createBatch", @http.Post, "/catalog/batch/import")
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
    .try_patch(
      "/catalog/{item}",
      req => {
        let item = req.param("item").unwrap_or("")
        guard catalog_items.get(item) is Some(@json.Object(stored)) else {
          return @web.Response::text("Item not found").status(404)
        }
        let query = req.validate_query(patch_query)
        let mode = @validation.json_at(["mode"], query)
        catalog_write(req, patch_contract, 200, record=body => {
          let updated = apply_catalog_patch(stored, body)
          if mode is None {
            catalog_items.set(item, updated)
          }
          updated
        })
      },
      body_limit=catalog_body_limit,
      json_limit=catalog_json_limit,
    )
    .try_put(
      "/catalog/{record}",
      req => {
        let item = req.param("record").unwrap_or("")
        guard catalog_items.contains(item) else {
          return @web.Response::text("Item not found").status(404)
        }
        catalog_write(req, contract, 200, record=body => {
          catalog_items.set(item, body)
          body
        })
      },
      body_limit=catalog_body_limit,
      json_limit=catalog_json_limit,
    )
    .try_post("/catalog/{item}/capitalize", req => {
      let item = req.param("item").unwrap_or("")
      guard catalog_items.get(item) is Some(@json.Object(stored)) &&
        stored.get("title") is Some(@json.String(title)) else {
        return @web.Response::text("Item not found").status(404)
      }
      let updated = stored.copy()
      updated["title"] = @json.Json::string(title.to_upper())
      catalog_items.set(item, @json.Json::object(updated))
      @web.Response::no_content()
    })
    .name_route("capitalizeItem", @http.Post, "/catalog/{item}/capitalize")
    .name_route("replaceItem", @http.Put, "/catalog/{record}")
    .name_route("create", @http.Post, "/catalog")
    .name_route("headItem", @http.Head, "/catalog/{item}")
    .name_route("deleteItem", @http.Delete, "/catalog/{item}")
    .name_route("update", @http.Patch, "/catalog/{item}")
  let attachment_metadata = attachment_metadata_contract()
  let app = with_catalog_attachment(app, attachment_metadata)
  let document = catalog_document(
    app, contract, patch_contract, lookup_contract, collection_item_contract, lookup_query,
    actor_contract, patch_query, batch_rule, form_contract, attachment_metadata,
    list_query,
  )
  let pack = @resource.Pack::new([
    @resource.Entry::new(
      "openapi.json",
      "application/json",
      @utf8.encode(document.stringify()),
    ),
  ])
  let app = app.try_get("/openapi.json", @resource.pack_handler(pack))
  let coverage = @openapi.audit_named_route_document(app, document, excluded=[
    ("GET", "/openapi.json"),
  ])
  guard coverage ==
    [@openapi.NamedRouteCoverage::Excluded(verb="GET", pattern="/openapi.json")] else {
    abort("unexpected catalog route coverage: " + @debug.to_string(coverage))
  }
  let args = @env.args()
  if args.length() == 2 && args[1] == "serve" {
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
  batch_rule : @validation.JsonFieldRule,
  form_contract : @validation.JsonObjectContract,
  attachment_metadata : @validation.JsonObjectContract,
  list_query : @validation.JsonObjectContract,
) -> Json raise {
  let write_statuses : (Int32, String) -> Array[@openapi.ResponseDescription] = (
    code : Int32,
    description : String,
  ) => {
    [
      { status: code, description, },
      { status: 400, description: "Invalid JSON body", },
      { status: 413, description: "Request body exceeds the byte limit", },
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
  let plain : Map[String, Json] = Map([("text/plain", { "type": "string" })])
  let lookup_vary : Map[String, Json] = Map([
    (
      "Vary",
      {
        "description": "The response depends on the requested media type and display metadata",
        "schema": {
          "type": "string",
          "enum": ["Accept, " + catalog_actor_header],
        },
      },
    ),
  ])
  let lookup_error_vary : Map[String, Json] = Map([
    (
      "Vary",
      {
        "description": "Lookup validates display metadata before media selection",
        "schema": { "type": "string", "enum": [catalog_actor_header] },
      },
    ),
  ])
  let array_items : Json = {
    "type": "array",
    "items": collection_item_contract.schema(),
  }
  let document = @openapi.named_route_document(
    app,
    [
      catalog_capabilities_contract(),
      {
        name: "listItems",
        body: None,
        responses: [
          { status: 200, description: "Items ordered by item ID", },
          { status: 422, description: "Title filter validation failed", },
        ],
      },
      {
        name: "capitalizeItem",
        body: None,
        responses: [
          { status: 204, description: "Stored title capitalized", },
          { status: 404, description: "Item not found", },
        ],
      },
      {
        name: "create",
        body: Some((contract, true)),
        responses: write_statuses(
          201, "Created; Location identifies the new item path",
        ),
      },
      {
        name: "uploadAttachment",
        body: None,
        responses: [
          { status: 200, description: "Attachment replaced", },
          { status: 201, description: "Attachment stored", },
          { status: 400, description: "Invalid upload", },
          { status: 413, description: "Upload exceeds the byte limit", },
          { status: 415, description: "Unsupported media type", },
          { status: 422, description: "Metadata validation failed", },
        ],
      },
      {
        name: "downloadAttachment",
        body: None,
        responses: [
          { status: 200, description: "Stored attachment bytes", },
          { status: 404, description: "No attachment", },
        ],
      },
      {
        name: "attachmentMetadata",
        body: None,
        responses: [
          { status: 200, description: "Stored attachment metadata", },
          { status: 404, description: "No attachment", },
        ],
      },
      {
        name: "createForm",
        body: None,
        responses: [
          { status: 201, description: "Created from submitted fields", },
          { status: 400, description: "Invalid form body", },
          { status: 413, description: "Request body exceeds the byte limit", },
          { status: 415, description: "Unsupported media type", },
          { status: 422, description: "Validation failed", },
        ],
      },
      {
        name: "createBatch",
        body: None,
        responses: write_statuses(201, "Batch created; plain text receipt"),
      },
      {
        name: "lookup",
        body: None,
        responses: [
          { status: 200, description: "Lookup", },
          { status: 400, description: "Invalid lookup query", },
          { status: 406, description: "No acceptable item representation", },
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
    bodyless_operations=Set(["capitalizeItem"]),
    schema_components=Map([("CatalogImport", batch_rule.schema())]),
    media=Map([
      (
        "uploadAttachment",
        {
          request: Some(
            (
              Map([
                (
                  "multipart/form-data",
                  attachment_request_schema(attachment_metadata),
                ),
              ]),
              true,
            ),
          ),
          responses: Map([(400, plain), (413, plain), (415, plain)]),
        },
      ),
      (
        "downloadAttachment",
        {
          request: None,
          responses: Map([
            (
              200,
              Map([
                (
                  "application/octet-stream",
                  { "type": "string", "format": "binary" },
                ),
              ]),
            ),
            (404, plain),
          ]),
        },
      ),
      ("attachmentMetadata", { request: None, responses: Map([(404, plain)]), }),
      (
        "createForm",
        {
          request: Some(
            (
              Map([
                ("application/x-www-form-urlencoded", form_contract.schema()),
              ]),
              true,
            ),
          ),
          responses: Map([(400, plain), (413, plain), (415, plain)]),
        },
      ),
      (
        "createBatch",
        {
          request: Some(
            (
              Map([
                (
                  "application/json",
                  { "$ref": "#/components/schemas/CatalogImport" },
                ),
              ]),
              true,
            ),
          ),
          responses: Map([
            (201, plain),
            (400, plain),
            (413, plain),
            (415, plain),
          ]),
        },
      ),
      (
        "listItems",
        {
          request: None,
          responses: Map([(200, Map([("application/json", array_items)]))]),
        },
      ),
      (
        "create",
        {
          request: None,
          responses: Map([(400, plain), (413, plain), (415, plain)]),
        },
      ),
      (
        "lookup",
        {
          request: None,
          responses: Map([
            (200, plain),
            (400, plain),
            (404, plain),
            (406, plain),
          ]),
        },
      ),
      ("capitalizeItem", { request: None, responses: Map([(404, plain)]), }),
      ("deleteItem", { request: None, responses: Map([(404, plain)]), }),
      (
        "update",
        {
          request: None,
          responses: Map([
            (400, plain),
            (404, plain),
            (413, plain),
            (415, plain),
          ]),
        },
      ),
      (
        "replaceItem",
        {
          request: None,
          responses: Map([
            (400, plain),
            (404, plain),
            (413, plain),
            (415, plain),
          ]),
        },
      ),
    ]),
    response_links=Map([
      (
        "deleteItem",
        Map([
          (
            204,
            Map([
              (
                "listRemainingItems",
                {
                  operation_id: "listItems",
                  description: Some("Read the catalog after deletion"),
                },
              ),
            ]),
          ),
        ]),
      ),
    ]),
    response_headers=Map([
      ("catalogCapabilities", Map([(204, catalog_capabilities_headers())])),
      (
        "lookup",
        Map([
          (200, lookup_vary),
          (400, lookup_error_vary),
          (404, lookup_error_vary),
          (406, lookup_vary),
          (422, lookup_error_vary),
        ]),
      ),
      (
        "uploadAttachment",
        Map([
          (
            201,
            Map([
              (
                "Location",
                {
                  "description": "Relative path of the stored attachment",
                  "schema": { "type": "string", "format": "uri-reference" },
                },
              ),
            ]),
          ),
        ]),
      ),
      (
        "create",
        Map([
          (
            201,
            Map([
              (
                "Location",
                {
                  "description": "Relative path of the created catalog item",
                  "schema": { "type": "string", "format": "uri-reference" },
                },
              ),
            ]),
          ),
        ]),
      ),
    ]),
    response_contracts=Map([
      (
        "uploadAttachment",
        Map([(200, attachment_metadata), (201, attachment_metadata)]),
      ),
      ("attachmentMetadata", Map([(200, attachment_metadata)])),
      ("createForm", Map([(201, form_contract)])),
      ("create", Map([(201, contract)])),
      ("lookup", Map([(200, lookup_contract)])),
      ("update", Map([(200, contract)])),
      ("replaceItem", Map([(200, contract)])),
    ]),
    query_fields=Map([
      ("lookup", [{ name: "include_note", kind: Boolean, required: false, }]),
    ]),
    query_contracts=Map([
      ("lookup", lookup_query),
      ("update", patch_query),
      ("listItems", list_query),
    ]),
    header_contracts=Map([("lookup", actor_contract)]),
    title="Live catalog",
    version="1",
  )
  declare_validation_errors(document)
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
  titles~ : Array[String] = [],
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
    if !titles.is_empty() {
      guard entry.get("title") is Some(@json.String(title)) &&
        titles.contains(title) else {
        continue
      }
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
      ("/catalog", "get"),
      ("/catalog", "post"),
      ("/catalog/batch/import", "post"),
      ("/catalog/form/create", "post"),
      ("/catalog/attachments", "post"),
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
fn catalog_has_json_media(req : @web.Request) -> Bool {
  let content_type = req.header("Content-Type").unwrap_or("")
  let media = content_type.split(";").next().unwrap_or("").trim()
  @http.ascii_eq_ignore_case(media, "application/json")
}

///|
fn catalog_write(
  req : @web.Request,
  contract : @validation.JsonObjectContract,
  status : Int32,
  record? : (Json) -> Json,
  location? : String,
) -> @web.Response raise {
  guard catalog_has_json_media(req) else {
    return @web.Response::text("Expected application/json").status(415)
  }
  let body = req.validate_json(contract)
  let output = match record {
    Some(write) => write(body)
    None => body
  }
  let response = @web.Response::json(output).status(status)
  match location {
    Some(path) => response.header("Location", path)
    None => response
  }
}

///|
fn apply_catalog_patch(stored : Map[String, Json], patch : Json) -> Json {
  let updated = stored.copy()
  if patch is @json.Object(fields) {
    copy_catalog_fields(fields, updated)
    if fields.get("note") is Some(@json.Null) {
      updated.remove("note")
    }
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
