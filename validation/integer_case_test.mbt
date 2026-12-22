///|
test "the integer field rule enforces integrality without a redundant flag" {
  let bounds = @validation.JsonNumberRule::new(min=1.0, max=5.0)
  let integer = @validation.JsonFieldRule::Integer(bounds)
  let number = @validation.JsonFieldRule::Number(bounds)
  let explicit = @validation.JsonFieldRule::Number(
    @validation.JsonNumberRule::new(min=1.0, max=5.0, integer=true),
  )
  let integer_schema : Json = { "type": "integer", "minimum": 1, "maximum": 5 }
  let number_schema : Json = { "type": "number", "minimum": 1, "maximum": 5 }
  let fractional = @json.Json::number(2.5)
  assert_eq(
    integer.validate(["priority"], fractional).map(issue => issue.code),
    ["type"],
  )
  assert_true(integer.validate(["priority"], @json.Json::number(3)).is_empty())
  assert_eq(integer.schema(), integer_schema)
  assert_true(number.validate(["priority"], fractional).is_empty())
  assert_eq(number.schema(), number_schema)
  assert_eq(
    explicit.validate(["priority"], fractional),
    integer.validate(["priority"], fractional),
  )
  assert_eq(explicit.schema(), integer_schema)
}
