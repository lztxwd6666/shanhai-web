///|
fn contract_with_constraints() -> @validation.JsonObjectContract raise {
  let detail = @validation.JsonObjectContract::new(
    [{ name: "code", kind: String, required: true, }],
    rules=Map([
      (
        "code",
        @validation.JsonFieldRule::String(
          @validation.JsonStringRule::new(one_of=["a", "b"]),
        ),
      ),
    ]),
  )
  let fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
    { name: "state", kind: String, required: false, },
    { name: "priority", kind: Number, required: false, },
    { name: "tags", kind: Array, required: false, },
    { name: "detail", kind: Object, required: false, },
    { name: "entries", kind: Array, required: false, },
  ]
  let rules = Map([
    (
      "state",
      @validation.JsonFieldRule::String(
        @validation.JsonStringRule::new(one_of=["draft", "ready"]),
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
    ("detail", @validation.JsonFieldRule::Object(detail)),
    (
      "entries",
      @validation.JsonFieldRule::Array(
        @validation.JsonArrayRule::new(
          items=@validation.JsonFieldRule::Object(detail),
        ),
      ),
    ),
  ])
  @validation.JsonObjectContract::new(fields[:], rules~)
}

///|
/// A small evaluator for the JSON Schema/OpenAPI subset emitted by validation
/// contracts. It checks the same samples as the validator in parity tests.
fn schema_accepts(schema : @json.Json, value : @json.Json) -> Bool {
  guard schema is @json.Object(keywords) else { return true }
  if keywords.get("enum") is Some(@json.Array(allowed)) {
    if !allowed.contains(value) {
      return false
    }
  }
  if keywords.get("type") is Some(@json.String(kind)) {
    let type_ok = match (kind, value) {
      ("string", @json.String(_)) => true
      ("number", @json.Number(n, ..)) => n.is_finite()
      ("integer", @json.Number(n, ..)) => n.is_finite() && n.trunc() == n
      ("boolean", @json.True | @json.False) => true
      ("array", @json.Array(_)) => true
      ("object", @json.Object(_)) => true
      _ => false
    }
    if !type_ok {
      return false
    }
  }
  match value {
    @json.String(text) => {
      let length = text.char_length().to_double()
      if keywords.get("minLength") is Some(@json.Number(min, ..)) &&
        length < min {
        return false
      }
      if keywords.get("maxLength") is Some(@json.Number(max, ..)) &&
        length > max {
        return false
      }
    }
    @json.Number(number, ..) => {
      if keywords.get("minimum") is Some(@json.Number(min, ..)) && number < min {
        return false
      }
      if keywords.get("maximum") is Some(@json.Number(max, ..)) && number > max {
        return false
      }
    }
    @json.Array(items) => {
      if keywords.get("minItems") is Some(@json.Number(min, ..)) &&
        items.length().to_double() < min {
        return false
      }
      if keywords.get("maxItems") is Some(@json.Number(max, ..)) &&
        items.length().to_double() > max {
        return false
      }
      if keywords.get("items") is Some(item_schema) {
        for item in items {
          if !schema_accepts(item_schema, item) {
            return false
          }
        }
      }
    }
    @json.Object(properties) => {
      if keywords.get("required") is Some(@json.Array(required)) {
        for name in required {
          guard name is @json.String(key) && properties.contains(key) else {
            return false
          }
        }
      }
      if keywords.get("properties") is Some(@json.Object(declared)) {
        for name, property_schema in declared {
          if properties.get(name) is Some(property_value) {
            if !schema_accepts(property_schema, property_value) {
              return false
            }
          }
        }
      }
    }
    _ => ()
  }
  true
}

///|
test "OpenAPI body schema and contract validator agree on the same samples" {
  let contract = contract_with_constraints()
  let app = @web.App::new()
    .try_post("/items", _ => @web.Response::text("ok"))
    .name_route("create", @http.Post, "/items")
  let document = @openapi.named_contract_routes_document(
    app,
    [
      {
        name: "create",
        body: Some((contract, true)),
        responses: [{ status: 201, description: "Created", }],
      },
    ],
    response_contracts=Map([("create", Map([(201, contract)]))]),
    title="Constrained",
    version="1",
  )
  guard @validation.json_at(
      [
        "paths", "/items", "post", "requestBody", "content", "application/json",
        "schema",
      ],
      document,
    )
    is Some(schema) else {
    fail("missing request schema")
  }
  assert_eq(schema, contract.schema())
  let samples : Array[@json.Json] = [
    {
      "title": "ok",
      "state": "ready",
      "priority": 4,
      "tags": ["x"],
      "detail": { "code": "a" },
      "entries": [{ "code": "b" }],
    },
    {
      "title": "ok",
      "state": "bad",
      "priority": 4.5,
      "tags": [],
      "detail": { "code": "c" },
      "entries": [{ "code": "c" }],
    },
    { "state": "ready", "priority": 9, "tags": ["x", "y", "z"] },
    { "title": "ok", "tags": [2], "detail": { "code": "a" }, "entries": [] },
    {
      "title": "ok",
      "priority": 1,
      "tags": ["a", "b"],
      "detail": { "code": "b" },
    },
  ]
  for sample in samples {
    assert_eq(
      contract.validate(sample).is_empty(),
      schema_accepts(schema, sample),
    )
  }
  assert_eq(contract.validate(samples[0]), [])
  assert_true(schema_accepts(schema, samples[0]))
  assert_false(schema_accepts(schema, samples[1]))
  assert_false(schema_accepts(schema, samples[2]))
  assert_false(schema_accepts(schema, samples[3]))
}

///|
test "OpenAPI response contract carries the same nested constraints" {
  let contract = contract_with_constraints()
  let app = @web.App::new()
    .try_get("/items", _ => @web.Response::json({ "title": "ok" }))
    .name_route("read", @http.Get, "/items")
  let document = @openapi.named_contract_routes_document(
    app,
    [
      {
        name: "read",
        body: None,
        responses: [{ status: 200, description: "OK", }],
      },
    ],
    response_contracts=Map([("read", Map([(200, contract)]))]),
    title="Constrained response",
    version="1",
  )
  assert_eq(
    @validation.json_at(
      [
        "paths", "/items", "get", "responses", "200", "content", "application/json",
        "schema",
      ],
      document,
    ),
    Some(contract.schema()),
  )
  let valid : @json.Json = { "title": "ok", "entries": [{ "code": "a" }] }
  assert_eq(contract.validate(valid), [])
  assert_true(schema_accepts(contract.schema(), valid))
  assert_false(
    schema_accepts(contract.schema(), {
      "title": "ok",
      "entries": [{ "code": "c" }],
    }),
  )
}
