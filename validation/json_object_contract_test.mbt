///|
test "object contract reuses ordinary fields and matching Unicode length rules" {
  let fields : Array[JsonField] = [
    { name: "name", kind: String, required: true, },
    { name: "caption", kind: String, required: false, },
    { name: "edition", kind: Number, required: false, },
  ]
  let bounds = JsonStringLength::new(min=2, max=3)
  let lengths = Map([("name", bounds), ("caption", bounds)])
  let contract = JsonObjectContract::new(fields[:], lengths~)
  fields.clear()
  lengths.clear()
  let exact : @json.Json = {
    "type": "object",
    "properties": {
      "name": { "type": "string", "minLength": 2, "maxLength": 3 },
      "caption": { "type": "string", "minLength": 2, "maxLength": 3 },
      "edition": { "type": "number" },
    },
    "required": ["name"],
  }
  assert_eq(contract.schema(), exact)
  let ok : @json.Json = { "name": "A🌿", "edition": 1 }
  assert_eq(contract.validate(ok), [])
  let wrong : @json.Json = {
    "name": "🌿",
    "caption": null,
    "edition": "second",
  }
  assert_eq(contract.validate(wrong).map(issue => (issue.path, issue.code)), [
    (["name"], "length"),
    (["caption"], "type"),
    (["edition"], "type"),
  ])
}

///|
test "object contract rejects length metadata on unknown and nonstring properties" {
  let fields : Array[JsonField] = [
    { name: "edition", kind: Number, required: true, },
  ]
  let bounds = JsonStringLength::new(min=2)
  for name in ["edition", "caption"] {
    let rejected = try
      JsonObjectContract::new(fields[:], lengths=Map([(name, bounds)]))
    catch {
      JsonObjectContractError::NotStringProperty(key) => Some(key)
      error => raise error
    } noraise {
      _ => None
    }
    assert_eq(rejected, Some(name))
  }
}

///|
test "closed object rejects undeclared fields and describes the same policy" {
  let open_contract = JsonObjectContract::new([
    { name: "title", kind: String, required: false, },
  ])
  let contract = open_contract.closed()
  let payload : @json.Json = { "titel": "Ash", "title": "Oak", "edition": 2 }
  assert_eq(open_contract.validate(payload), [])
  assert_eq(open_contract.schema(), {
    "type": "object",
    "properties": { "title": { "type": "string" } },
  })
  assert_eq(
    contract
    .validate(payload)
    .map(issue => (issue.path, issue.code, issue.args)),
    [
      (["edition"], "unknown_property", Map([])),
      (["titel"], "unknown_property", Map([])),
    ],
  )
  assert_eq(contract.validate({ "title": "Oak" }), [])
  assert_eq(contract.validate({}), [])
  assert_eq(contract.schema(), {
    "type": "object",
    "properties": { "title": { "type": "string" } },
    "additionalProperties": false,
  })
}

///|
test "nested closed object uses the containing property path and schema" {
  let child = JsonObjectContract::new([
    { name: "title", kind: String, required: true, },
  ]).closed()
  let parent = JsonObjectContract::new(
    [{ name: "book", kind: Object, required: true, }],
    rules=Map([("book", JsonFieldRule::Object(child))]),
  )
  assert_eq(
    parent
    .validate({ "book": { "title": "Oak", "titel": "Ash" } })
    .map(issue => (issue.path, issue.code)),
    [(["book", "titel"], "unknown_property")],
  )
  assert_eq(parent.schema(), {
    "type": "object",
    "properties": {
      "book": {
        "type": "object",
        "properties": { "title": { "type": "string" } },
        "required": ["title"],
        "additionalProperties": false,
      },
    },
    "required": ["book"],
  })
}

///|
test "nullable string properties distinguish explicit null and required presence" {
  let contract = JsonObjectContract::new(
    [
      { name: "note", kind: String, required: false, },
      { name: "state", kind: String, required: true, },
    ],
    lengths=Map([("note", JsonStringLength::new(min=2, max=3))]),
    rules=Map([
      ("state", JsonFieldRule::String(JsonStringRule::new(one_of=["ready"]))),
    ]),
    nullable_strings=["note", "state"],
  ).closed()
  assert_eq(contract.validate({ "state": null }), [])
  assert_eq(contract.validate({ "state": "ready", "note": null }), [])
  assert_eq(contract.validate({ "state": "ready", "note": "ok" }), [])
  assert_eq(
    contract.validate({ "note": null }).map(issue => (issue.path, issue.code)),
    [(["state"], "missing")],
  )
  let expected : @json.Json = {
    "type": "object",
    "properties": {
      "note": {
        "type": "string",
        "nullable": true,
        "minLength": 2,
        "maxLength": 3,
      },
      "state": { "type": "string", "nullable": true, "enum": ["ready", null] },
    },
    "required": ["state"],
    "additionalProperties": false,
  }
  assert_eq(contract.schema(), expected)
}

///|
test "nullable enum schema retains unique declared choices and one null" {
  let contract = JsonObjectContract::new(
    [{ name: "state", kind: String, required: true, }],
    rules=Map([
      (
        "state",
        JsonFieldRule::String(JsonStringRule::new(one_of=["ready", "ready"])),
      ),
    ]),
    nullable_strings=["state"],
  )
  assert_eq(contract.validate({ "state": null }), [])
  assert_eq(contract.validate({ "state": "ready" }), [])
  assert_eq(contract.schema(), {
    "type": "object",
    "properties": {
      "state": { "type": "string", "nullable": true, "enum": ["ready", null] },
    },
    "required": ["state"],
  })
}
