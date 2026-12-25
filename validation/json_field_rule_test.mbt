///|
test "string rule shares length and enum validation with schema" {
  let rule = JsonStringRule::new(min=2, max=5, one_of=["draft", "ready"])
  let path = ["state"]
  assert_eq(rule.validate(path, @json.Json::string("ready")), [])
  let issues = rule.validate(path, @json.Json::string("x"))
  assert_eq(issues.map(issue => (issue.path, issue.code)), [
    (["state"], "length"),
    (["state"], "one_of"),
  ])
  assert_eq(issues[0], string_length(["state"], "x", min=2, max=5).unwrap())
  assert_eq(issues[1], one_of(["state"], "x", ["draft", "ready"]).unwrap())
  assert_eq(rule.validate(path, @json.null), [
    json_type(["state"], Some(@json.null), expected=String).unwrap(),
  ])
  assert_eq(rule.schema(), {
    "type": "string",
    "minLength": 2,
    "maxLength": 5,
    "enum": ["draft", "ready"],
  })
}

///|
test "string rule renders unique enum choices without changing validation" {
  let choices = ["ready", "draft", "ready", "Draft", "draft"]
  let rule = JsonStringRule::new(one_of=choices)
  for value in choices {
    assert_eq(rule.validate(["state"], @json.Json::string(value)), [])
  }
  assert_eq(rule.validate(["state"], @json.Json::string("archived")), [
    one_of(["state"], "archived", choices).unwrap(),
  ])
  assert_eq(rule.schema(), {
    "type": "string",
    "enum": ["ready", "draft", "Draft"],
  })
}

///|
test "string rule rejects invalid declarations" {
  let negative = try JsonStringRule::new(min=-1) catch {
    JsonStringRuleError::NegativeBound(value) => Some(value)
    error => raise error
  } noraise {
    _ => None
  }
  let inverted = try JsonStringRule::new(min=3, max=2) catch {
    JsonStringRuleError::InvertedBounds(min~, max~) => Some((min, max))
    error => raise error
  } noraise {
    _ => None
  }
  let empty = try JsonStringRule::new(one_of=[]) catch {
    JsonStringRuleError::EmptyEnum => Some("empty")
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(negative, Some(-1))
  assert_eq(inverted, Some((3, 2)))
  assert_eq(empty, Some("empty"))
}

///|
test "number and integer rules align bounds and integral type" {
  let number = JsonNumberRule::new(min=1.5, max=5.0)
  let path = ["rating"]
  assert_eq(number.validate(path, @json.Json::number(1.5)), [])
  assert_eq(number.validate(path, @json.Json::number(5.0)), [])
  assert_eq(
    number
    .validate(path, @json.Json::number(5.1))
    .map(i => (i.path, i.code, i.args)),
    [(["rating"], "range", { "min": 1.5, "max": 5.0 })],
  )
  assert_eq(
    number.validate(path, @json.Json::string("5")).map(i => (i.code, i.args)),
    [("type", { "expected": "number", "actual": "string" })],
  )
  assert_eq(number.schema(), {
    "type": "number",
    "minimum": 1.5,
    "maximum": 5.0,
  })

  let integer = JsonNumberRule::new(min=1.0, max=5.0, integer=true)
  assert_eq(integer.validate(path, @json.Json::number(3.0)), [])
  assert_eq(
    integer.validate(path, @json.Json::number(3.5)).map(i => (i.code, i.args)),
    [("type", { "expected": "integer", "actual": "number" })],
  )
  assert_eq(integer.validate(path, @json.Json::number(6.0)).map(i => i.code), [
    "range",
  ])
  assert_eq(integer.schema(), {
    "type": "integer",
    "minimum": 1.0,
    "maximum": 5.0,
  })
}

///|
test "number rule rejects non-finite and inverted bounds" {
  let nonfinite = try JsonNumberRule::new(min=@double.not_a_number) catch {
    JsonNumberRuleError::NonFiniteBound(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  let inverted = try JsonNumberRule::new(min=2.0, max=1.0) catch {
    JsonNumberRuleError::InvertedBounds(min~, max~) => Some((min, max))
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(nonfinite, Some("min"))
  assert_eq(inverted, Some((2.0, 1.0)))
}

///|
test "array rule enforces item counts and recursive item rules" {
  let string_rule = JsonFieldRule::String(JsonStringRule::new(min=1))
  let rule = JsonArrayRule::new(min=1, max=2, items=string_rule)
  let path = ["tags"]
  assert_eq(rule.validate(path, @json.Json::array([@json.Json::string("a")])), [])
  let issues = rule.validate(
    path,
    @json.Json::array([
      @json.Json::string("a"),
      @json.Json::string("b"),
      @json.Json::string("c"),
    ]),
  )
  assert_eq(issues.map(i => (i.path, i.code)), [(["tags"], "length")])
  let empty = rule.validate(path, @json.Json::array([]))
  assert_eq(empty.map(i => (i.path, i.code)), [(["tags"], "length")])
  let bad_item = rule.validate(path, @json.Json::array([@json.null]))
  assert_eq(bad_item.map(i => (i.path, i.code)), [(["tags", "0"], "type")])
  assert_eq(rule.validate(path, @json.Json::object(Map([]))).map(i => i.code), [
    "type",
  ])
  assert_eq(rule.schema(), {
    "type": "array",
    "items": { "type": "string", "minLength": 1 },
    "minItems": 1,
    "maxItems": 2,
  })
  let kind_rule = JsonArrayRule::new(
    items=JsonFieldRule::Kind(JsonKind::Boolean),
  )
  assert_eq(kind_rule.schema(), {
    "type": "array",
    "items": { "type": "boolean" },
  })
  let negative = try JsonArrayRule::new(max=-1) catch {
    JsonArrayRuleError::NegativeBound(value) => Some(value)
    error => raise error
  } noraise {
    _ => None
  }
  let inverted = try JsonArrayRule::new(min=2, max=1) catch {
    JsonArrayRuleError::InvertedBounds(min~, max~) => Some((min, max))
    error => raise error
  } noraise {
    _ => None
  }
  let null_item = try
    JsonArrayRule::new(items=JsonFieldRule::Kind(JsonKind::Null))
  catch {
    JsonArrayRuleError::UnsupportedNullItem => Some("null")
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(negative, Some(-1))
  assert_eq(inverted, Some((2, 1)))
  assert_eq(null_item, Some("null"))
}

///|
test "contract rules cover nested objects and arrays consistently" {
  let detail = JsonObjectContract::new(
    [{ name: "code", kind: String, required: true, }],
    rules=Map([
      ("code", JsonFieldRule::String(JsonStringRule::new(one_of=["a", "b"]))),
    ]),
  )
  let fields : Array[JsonField] = [
    { name: "title", kind: String, required: true, },
    { name: "state", kind: String, required: false, },
    { name: "rating", kind: Number, required: false, },
    { name: "tags", kind: Array, required: false, },
    { name: "detail", kind: Object, required: false, },
    { name: "entries", kind: Array, required: false, },
  ]
  let rules = Map([
    (
      "state",
      JsonFieldRule::String(JsonStringRule::new(one_of=["draft", "ready"])),
    ),
    (
      "rating",
      JsonFieldRule::Integer(
        JsonNumberRule::new(min=1.0, max=5.0, integer=true),
      ),
    ),
    (
      "tags",
      JsonFieldRule::Array(
        JsonArrayRule::new(min=1, max=2, items=JsonFieldRule::Kind(String)),
      ),
    ),
    ("detail", JsonFieldRule::Object(detail)),
    (
      "entries",
      JsonFieldRule::Array(
        JsonArrayRule::new(items=JsonFieldRule::Object(detail)),
      ),
    ),
  ])
  let contract = JsonObjectContract::new(fields[:], rules~)
  assert_eq(contract.schema(), {
    "type": "object",
    "properties": {
      "title": { "type": "string" },
      "state": { "type": "string", "enum": ["draft", "ready"] },
      "rating": { "type": "integer", "minimum": 1.0, "maximum": 5.0 },
      "tags": {
        "type": "array",
        "items": { "type": "string" },
        "minItems": 1,
        "maxItems": 2,
      },
      "detail": {
        "type": "object",
        "properties": { "code": { "type": "string", "enum": ["a", "b"] } },
        "required": ["code"],
      },
      "entries": {
        "type": "array",
        "items": {
          "type": "object",
          "properties": { "code": { "type": "string", "enum": ["a", "b"] } },
          "required": ["code"],
        },
      },
    },
    "required": ["title"],
  })
  let valid : @json.Json = {
    "title": "ok",
    "state": "ready",
    "rating": 4,
    "tags": ["x"],
    "detail": { "code": "a" },
    "entries": [{ "code": "b" }],
  }
  assert_eq(contract.validate(valid), [])
  let invalid : @json.Json = {
    "title": "ok",
    "state": "bad",
    "rating": 4.5,
    "tags": [],
    "detail": { "code": "c" },
    "entries": [{ "code": "c" }],
  }
  assert_eq(contract.validate(invalid).map(i => (i.path, i.code)), [
    (["state"], "one_of"),
    (["rating"], "type"),
    (["tags"], "length"),
    (["detail", "code"], "one_of"),
    (["entries", "0", "code"], "one_of"),
  ])
}

///|
test "contract rejects unknown, mismatched, and overlapping rule assignments" {
  let fields : Array[JsonField] = [
    { name: "title", kind: String, required: true, },
    { name: "rating", kind: Number, required: false, },
  ]
  let unknown = try
    JsonObjectContract::new(
      fields[:],
      rules=Map([("missing", JsonFieldRule::String(JsonStringRule::new()))]),
    )
  catch {
    JsonObjectRuleError::UnknownProperty(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  let mismatch = try
    JsonObjectContract::new(
      fields[:],
      rules=Map([("title", JsonFieldRule::Number(JsonNumberRule::new()))]),
    )
  catch {
    JsonObjectRuleError::KindMismatch(name~, expected~) =>
      Some((name, expected))
    error => raise error
  } noraise {
    _ => None
  }
  let duplicate = try
    JsonObjectContract::new(
      fields[:],
      lengths=Map([("title", JsonStringLength::new(min=1))]),
      rules=Map([("title", JsonFieldRule::String(JsonStringRule::new(min=1)))]),
    )
  catch {
    JsonObjectRuleError::DuplicateConstraint(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(unknown, Some("missing"))
  assert_eq(mismatch, Some(("title", "string")))
  assert_eq(duplicate, Some("title"))
}

///|
test "integral number rule uses retained decimal spelling instead of rounded fraction" {
  let rule = JsonNumberRule::new(integer=true)
  for text in ["2.00", "20e-1", "-2.00", "0.000", "1200e-2", "1.2e1"] {
    let value = @json.parse(text, preserve_number_repr=true)
    assert_eq(rule.validate(["priority"], value), [])
  }
  for text in ["2.0000000000000001", "1.2e0", "12e-2", "-1.0000000000000001"] {
    let value = @json.parse(text, preserve_number_repr=true)
    assert_eq(rule.validate(["priority"], value).map(i => i.code), ["type"])
  }
}

///|
test "bare array item kind emits the required unconstrained items schema" {
  let rule = JsonFieldRule::Kind(Array)
  let groups = JsonArrayRule::new(min=1, max=2, items=rule)
  assert_eq(rule.schema(), { "type": "array", "items": {} })
  assert_eq(groups.schema(), {
    "type": "array",
    "minItems": 1,
    "maxItems": 2,
    "items": { "type": "array", "items": {} },
  })
  assert_eq(groups.validate([], [["paper", "wood"], []]), [])
}
