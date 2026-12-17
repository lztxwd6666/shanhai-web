///|
test "JSON string length shares exact inclusive Unicode bounds with its schema" {
  let contract = JsonStringLength::new(min=2, max=2)
  let expected : @json.Json = {
    "type": "string",
    "minLength": 2,
    "maxLength": 2,
  }
  assert_eq(contract.schema(), expected)
  let path = ["title"]
  for text in ["A🌿", "e\u{301}"] {
    assert_eq(contract.validate(path, @json.Json::string(text)), None)
  }
  for text in ["🌿", "A🌿B"] {
    assert_eq(
      contract.validate(path, @json.Json::string(text)),
      string_length(path, text, min=2, max=2),
    )
    assert_true(contract.validate(path, @json.Json::string(text)) is Some(_))
  }
  assert_eq(
    contract.validate(path, @json.null),
    json_type(path, Some(@json.null), expected=String),
  )
}

///|
test "JSON string length handles omitted and zero bounds and rejects invalid declarations" {
  let expected : @json.Json = { "type": "string", "maxLength": 0 }
  let empty = JsonStringLength::new(max=0)
  assert_eq(empty.schema(), expected)
  assert_eq(empty.validate([], @json.Json::string("")), None)
  assert_true(empty.validate([], @json.Json::string(" ")) is Some(_))
  let negative = try JsonStringLength::new(min=-1) catch {
    JsonStringLengthError::NegativeBound(value) => Some(value)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(negative, Some(-1))
  let inverted = try JsonStringLength::new(min=3, max=2) catch {
    JsonStringLengthError::InvertedBounds(min~, max~) => Some((min, max))
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(inverted, Some((3, 2)))
}
