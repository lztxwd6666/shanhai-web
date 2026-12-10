///|
/// Encode spans as an OTLP/HTTP JSON traces body.
///
/// The envelope is `resourceSpans[*].scopeSpans[*].spans[*]`, matching the OTLP
/// protobuf JSON mapping: trace/span ids are lowercase hex, nanosecond
/// timestamps and integer attribute values are decimal strings (JSON numbers
/// would lose 64-bit precision), and kind/status are numeric enums. A root
/// span omits `parentSpanId` rather than writing an empty one.
///
/// Pure function: a test can assert the wire shape without a collector.
pub fn encode_otlp_traces(
  spans : Array[Span],
  service_name~ : String,
) -> String {
  let encoded = []
  for span in spans {
    let attributes = []
    for pair in span.attributes {
      let (key, value) = pair
      let json_value = match value {
        AttributeValue::StringValue(text) =>
          @json.Json::object(Map([("stringValue", @json.Json::string(text))]))
        AttributeValue::IntValue(number) =>
          @json.Json::object(
            Map([("intValue", @json.Json::string(number.to_string()))]),
          )
      }
      attributes.push(
        @json.Json::object(
          Map([("key", @json.Json::string(key)), ("value", json_value)]),
        ),
      )
    }
    let body = Map([
      ("traceId", @json.Json::string(span.trace_id)),
      ("spanId", @json.Json::string(span.span_id)),
      ("name", @json.Json::string(span.name)),
      ("kind", @json.Json::number(kind_number(span.kind).to_double())),
      (
        "startTimeUnixNano",
        @json.Json::string(span.start_unix_nano.to_string()),
      ),
      ("endTimeUnixNano", @json.Json::string(span.end_unix_nano.to_string())),
      ("attributes", @json.Json::array(attributes)),
      (
        "status",
        @json.Json::object(
          Map([
            ("code", @json.Json::number(status_code(span.status).to_double())),
          ]),
        ),
      ),
    ])
    if span.parent_span_id.length() > 0 {
      body["parentSpanId"] = @json.Json::string(span.parent_span_id)
    }
    encoded.push(@json.Json::object(body))
  }
  let resource_attributes = @json.Json::array([
    @json.Json::object(
      Map([
        ("key", @json.Json::string("service.name")),
        (
          "value",
          @json.Json::object(
            Map([("stringValue", @json.Json::string(service_name))]),
          ),
        ),
      ]),
    ),
  ])
  let scope_spans = @json.Json::object(
    Map([
      (
        "scope",
        @json.Json::object(
          Map([
            ("name", @json.Json::string("shanhai")),
            ("version", @json.Json::string("0.1.0")),
          ]),
        ),
      ),
      ("spans", @json.Json::array(encoded)),
    ]),
  )
  let root = @json.Json::object(
    Map([
      (
        "resourceSpans",
        @json.Json::array([
          @json.Json::object(
            Map([
              (
                "resource",
                @json.Json::object(Map([("attributes", resource_attributes)])),
              ),
              ("scopeSpans", @json.Json::array([scope_spans])),
            ]),
          ),
        ]),
      ),
    ]),
  )
  root.stringify()
}

///|
/// The OTLP numeric kind (0-5).
fn kind_number(kind : SpanKind) -> Int32 {
  match kind {
    Unspecified => 0
    Internal => 1
    Server => 2
    Client => 3
    Producer => 4
    Consumer => 5
  }
}

///|
/// The OTLP numeric status code (0 unset, 2 error).
fn status_code(status : SpanStatus) -> Int32 {
  match status {
    Unset => 0
    Failure => 2
  }
}

///|
/// POST a span batch to a collector.
///
/// The endpoint is the complete traces signal URL (`.../v1/traces`). An empty
/// batch is a no-op: there is nothing to report and no reason to touch the
/// network.
pub async fn export_spans(
  spans : Array[Span],
  config~ : ExporterConfig,
) -> Unit raise ExportError {
  if spans.length() == 0 {
    return
  }
  let body = encode_otlp_traces(spans, service_name=config.service_name)
  post_otlp(config, body)
}
