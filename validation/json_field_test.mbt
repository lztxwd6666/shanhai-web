///|
test "JSON field descriptors preserve order and distinguish null from omission" {
  let fields : Array[JsonField] = [
    { name: "display/name", kind: String, required: true, },
    { name: "subtitle", kind: String, required: false, },
    { name: "edition", kind: Number, required: true, },
    { name: "marker", kind: Null, required: true, },
    { name: "edition", kind: Boolean, required: true, },
  ]
  let body : @json.Json = { "edition": null, "marker": null, "extra": true }
  let issues = validate_json_object(body, fields[:])
  assert_eq(issues.map(issue => (issue.path, issue.code)), [
    (["display/name"], "missing"),
    (["edition"], "type"),
    (["edition"], "type"),
  ])
  assert_eq(
    issues[1],
    json_type(["edition"], Some(@json.null), expected=Number).unwrap(),
  )
  assert_eq(
    issues[2],
    json_type(["edition"], Some(@json.null), expected=Boolean).unwrap(),
  )
}

///|
test "JSON object descriptor reports one root violation on non-objects" {
  let fields : Array[JsonField] = [
    { name: "display/name", kind: String, required: true, },
  ]
  let samples : Array[@json.Json] = [null, [], "sample"]
  for body in samples {
    assert_eq(validate_json_object(body, fields[:]), [
      json_type([], Some(body), expected=Object).unwrap(),
    ])
  }
  let valid : @json.Json = { "display/name": "Aiko" }
  assert_eq(validate_json_object(valid, fields[:]), [])
}
