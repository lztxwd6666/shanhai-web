///|
test "form pairs project by declared cardinality without coercion" {
  let contract = @validation.JsonObjectContract::new(
    [
      { name: "title", kind: String, required: true, },
      { name: "tag", kind: Array, required: true, },
    ],
    rules=Map([
      (
        "tag",
        @validation.JsonFieldRule::Array(
          @validation.JsonArrayRule::new(
            items=@validation.JsonFieldRule::Kind(String),
          ),
        ),
      ),
    ]),
  )
  let pairs = [
    ("title", "007"),
    ("tag", "second"),
    ("note", "First"),
    ("tag", "first"),
    ("note", "Second"),
  ]
  let (result, issues) = contract.validate_form_pairs(pairs[:])
  let expected : Json = {
    "title": "007",
    "tag": ["second", "first"],
    "note": ["First", "Second"],
  }
  assert_eq(result, expected)
  assert_true(issues.is_empty())
  let (_, closed_issues) = contract.closed().validate_form_pairs(pairs[:])
  assert_eq(closed_issues.map(issue => (issue.path, issue.code)), [
    (["note"], "unknown_property"),
  ])
  let (single, issues) = contract.validate_form_pairs([
    ("title", "A"),
    ("tag", "only"),
  ])
  assert_true(issues.is_empty())
  assert_eq(single, ({ "title": "A", "tag": ["only"] } : Json))
  let (_, duplicates) = contract.validate_form_pairs([
    ("title", "A"),
    ("title", "B"),
    ("tag", "only"),
  ])
  assert_eq(duplicates.map(issue => (issue.path, issue.code)), [
    (["title"], "duplicate_field"),
  ])
}

///|
test "form projection explicitly rejects unsupported declarations" {
  for
    (name, kind) in [
      ("priority", @validation.JsonKind::Number),
      ("values", @validation.JsonKind::Array),
    ] {
    let contract = @validation.JsonObjectContract::new([
      { name, kind, required: false, },
    ])
    let outcome = try contract.validate_form_pairs([]) catch {
      @validation.FormContractError::UnsupportedField(field) => field
    } noraise {
      _ => ""
    }
    assert_eq(outcome, name)
  }
}

///|
test "nullable JSON string contracts do not coerce form text to null" {
  let contract = JsonObjectContract::new(
    [{ name: "note", kind: String, required: false, }],
    nullable_strings=["note"],
  )
  let name = try contract.validate_form_pairs([("note", "null")]) catch {
    FormContractError::UnsupportedField(name) => name
  } noraise {
    _ => "accepted"
  }
  assert_eq(name, "note")
}
