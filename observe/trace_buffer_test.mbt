///|
/// A minimal span for buffer tests.
fn buffer_span(name : String, sampled : Bool) -> Span {
  {
    trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
    span_id: "00f067aa0ba902b7",
    parent_span_id: "",
    name,
    kind: SpanKind::Internal,
    sampled,
    start_unix_nano: 1L,
    end_unix_nano: 2L,
    attributes: [],
    status: SpanStatus::Unset,
  }
}

///|
test "span buffer drops new spans at capacity" {
  let buffer = SpanBuffer::new(capacity=1)
  buffer.push(buffer_span("one", true))
  buffer.push(buffer_span("two", true))
  assert_eq(buffer.dropped(), 1UL)
  let drained = buffer.drain()
  assert_eq(drained.length(), 1)
  assert_eq(drained[0].name, "one")
  // Drain leaves the buffer empty.
  assert_eq(buffer.drain().length(), 0)
}

///|
test "span buffer ignores unsampled spans" {
  let buffer = SpanBuffer::new()
  buffer.push(buffer_span("quiet", false))
  assert_eq(buffer.dropped(), 0UL)
  assert_eq(buffer.drain().length(), 0)
}

///|
test "span buffer treats a negative capacity as zero" {
  let buffer = SpanBuffer::new(capacity=-1)
  buffer.push(buffer_span("one", true))
  assert_eq(buffer.dropped(), 1UL)
  assert_eq(buffer.drain().length(), 0)
}

///|
test "span buffer drains the oldest bounded batch and retains the rest" {
  let buffer = SpanBuffer::new(capacity=3)
  buffer.push(buffer_span("one", true))
  buffer.push(buffer_span("two", true))
  buffer.push(buffer_span("three", true))
  assert_eq(buffer.drain_batch(1).map(span => span.name), ["one"])
  buffer.push(buffer_span("unsampled", false))
  buffer.push(buffer_span("four", true))
  buffer.push(buffer_span("over capacity", true))
  assert_eq(buffer.dropped(), 1UL)
  assert_eq(buffer.drain_batch(2).map(span => span.name), ["two", "three"])
  assert_eq(buffer.drain().map(span => span.name), ["four"])
}

///|
test "zero batch limit leaves pending spans intact" {
  let buffer = SpanBuffer::new()
  buffer.push(buffer_span("one", true))
  assert_true(buffer.drain_batch(0).is_empty())
  assert_true(buffer.drain_batch(-1).is_empty())
  assert_eq(buffer.drain_batch(10).map(span => span.name), ["one"])
  assert_true(buffer.drain_batch(10).is_empty())
}

///|
test "span buffer snapshots a reused attribute array at each push" {
  let buffer = SpanBuffer::new()
  let attributes = [("batch.id", AttributeValue::IntValue(1L))]
  let first : Span = { ..buffer_span("first", true), attributes, }
  let encode = spans => encode_otlp_traces(spans, service_name="worker")
  let expected_first = encode([first])
  buffer.push(first)
  attributes[0] = ("batch.id", AttributeValue::IntValue(2L))
  let second : Span = { ..buffer_span("second", true), attributes, }
  let expected_second = encode([second])
  buffer.push(second)
  attributes.clear()
  assert_eq(encode(buffer.drain_batch(1)), expected_first)
  assert_eq(encode(buffer.drain()), expected_second)
}
