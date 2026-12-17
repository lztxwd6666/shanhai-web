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
