///|
/// A fixed span so the encoded shape is asserted against literal values.
fn fixed_span() -> Span {
  {
    trace_id: "0af7651916cd43dd8448eb211c80319c",
    span_id: "b7ad6b7169203331",
    parent_span_id: "",
    name: "GET",
    kind: SpanKind::Server,
    sampled: true,
    start_unix_nano: 1700000000000000000L,
    end_unix_nano: 1700000000100000000L,
    attributes: [
      ("http.request.method", AttributeValue::StringValue("GET")),
      ("http.response.status_code", AttributeValue::IntValue(200L)),
    ],
    status: SpanStatus::Unset,
  }
}

///|
test "otlp traces encode ids as hex" {
  let body = encode_otlp_traces([fixed_span()], service_name="checkout")
  assert_true(body.contains("\"resourceSpans\""))
  assert_true(body.contains("\"scopeSpans\""))
  assert_true(body.contains("\"traceId\":\"0af7651916cd43dd8448eb211c80319c\""))
  assert_true(body.contains("\"spanId\":\"b7ad6b7169203331\""))
  // Nanosecond timestamps are decimal strings, per the 64-bit JSON rule.
  assert_true(body.contains("\"startTimeUnixNano\":\"1700000000000000000\""))
  assert_true(body.contains("\"endTimeUnixNano\":\"1700000000100000000\""))
  // Kind and status are numeric enums.
  assert_true(body.contains("\"kind\":2"))
  assert_true(body.contains("\"code\":0"))
}

///|
test "otlp traces omit an empty parent span id" {
  let root = encode_otlp_traces([fixed_span()], service_name="checkout")
  assert_true(!root.contains("parentSpanId"))
  let child : Span = {
    ..fixed_span(),
    span_id: "00f067aa0ba902b7",
    parent_span_id: "b7ad6b7169203331",
  }
  let body = encode_otlp_traces([child], service_name="checkout")
  assert_true(body.contains("\"parentSpanId\":\"b7ad6b7169203331\""))
}

///|
test "otlp traces encode a failure status" {
  let span : Span = { ..fixed_span(), status: SpanStatus::Failure, }
  let body = encode_otlp_traces([span], service_name="checkout")
  assert_true(body.contains("\"status\":{\"code\":2}"))
}

///|
test "otlp traces carry the scope and service name" {
  let body = encode_otlp_traces([fixed_span()], service_name="checkout")
  assert_true(body.contains("\"key\":\"service.name\""))
  assert_true(body.contains("\"stringValue\":\"checkout\""))
  assert_true(body.contains("\"name\":\"shanhai\""))
  assert_true(body.contains("\"version\":\"0.1.0\""))
}

///|
test "otlp traces encode integer attributes as strings" {
  let body = encode_otlp_traces([fixed_span()], service_name="checkout")
  assert_true(body.contains("\"key\":\"http.response.status_code\""))
  assert_true(body.contains("\"intValue\":\"200\""))
  assert_true(body.contains("\"key\":\"http.request.method\""))
  assert_true(body.contains("\"stringValue\":\"GET\""))
  // An int attribute is not a bare JSON number.
  assert_true(!body.contains("\"intValue\":200"))
}

///|
async test "export spans with an empty batch does not post" {
  // Port 1 is closed; an empty batch must return before touching the network.
  let config = ExporterConfig::new(endpoint="http://127.0.0.1:1/v1/traces")
  export_spans([], config~)
}

///|
async test "export spans surfaces transport errors" {
  let config = ExporterConfig::new(endpoint="http://127.0.0.1:1/v1/traces")
  let mut raised = false
  export_spans([fixed_span()], config~) catch {
    ExportError::Transport(_) => raised = true
    ExportError::Encode(_) => ()
  }
  assert_true(raised)
}

///|
test "OTLP spans encode their own sampling decision as a numeric flag" {
  for (sampled, flags) in [(true, 1.0), (false, 0.0)] {
    let span = { ..fixed_span(), sampled, }
    let root = @json.parse(encode_otlp_traces([span], service_name="checkout"))
    guard otlp_field(root, "resourceSpans") is @json.Array([resource]) &&
      otlp_field(resource, "scopeSpans") is @json.Array([scope]) &&
      otlp_field(scope, "spans") is @json.Array([encoded]) else {
      fail("unexpected OTLP trace envelope")
    }
    assert_eq(otlp_field(encoded, "flags"), @json.Json::number(flags))
  }
}
