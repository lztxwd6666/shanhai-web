///|
test "nested required and type checks share field tokens" {
  let props : Map[String, @json.Json] = {
    "shipping": {
      "addresses": [{ "postal_code": 6008216, "unit": @json.null }],
    },
  }
  let body = @json.Json::object(props)
  let postal = ["shipping", "addresses", "0", "postal_code"]
  let city = ["shipping", "addresses", "0", "city"]
  assert_eq(json_at(city, body), None)
  assert_eq(
    json_at(["shipping", "addresses", "0", "unit"], body),
    Some(@json.null),
  )
  let errors = [
    required_at(city, body),
    json_type(postal, json_at(postal, body), expected=JsonKind::String),
  ].filter_map(issue => issue)
  assert_eq(errors.map(issue => (issue.path, issue.code)), [
    (city, "missing"),
    (postal, "type"),
  ])
}
