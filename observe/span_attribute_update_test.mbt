///|
test "updating a span attribute exports only its latest value" {
  let service = "workbench"
  let original = fixed_span()
    .attribute("work.phase", AttributeValue::StringValue("pending"))
    .attribute("work.items", AttributeValue::IntValue(2L))
  let original_json = encode_otlp_traces([original], service_name=service)
  let updated = original.attribute(
    "work.phase",
    AttributeValue::StringValue("complete"),
  )
  let body = encode_otlp_traces([updated], service_name=service)
  let expected =
    #|{"key":"work.phase","value":{"stringValue":"complete"}},{"key":"work.items","value":{"intValue":"2"}}
  assert_true(body.contains(expected), msg=body)
  assert_false(body.contains("\"stringValue\":\"pending\""), msg=body)
  assert_eq(updated.attributes.length(), original.attributes.length())
  assert_true(original_json.contains("\"stringValue\":\"pending\""))
  assert_eq(encode_otlp_traces([original], service_name=service), original_json)
}
