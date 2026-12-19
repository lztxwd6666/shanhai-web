///|
/// A span literal for the tests that do not exercise `Span::start`.
fn literal_span() -> Span {
  {
    trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
    span_id: "00f067aa0ba902b7",
    parent_span_id: "",
    name: "GET",
    kind: SpanKind::Server,
    sampled: true,
    start_unix_nano: 1700000000000000000L,
    end_unix_nano: 1700000000100000000L,
    attributes: [],
    status: SpanStatus::Unset,
  }
}

///|
test "child span inherits trace and parent" {
  let parent = match Span::start("parent", kind=SpanKind::Server) {
    Some(span) => span
    None => fail("system random unavailable")
  }
  // A root span starts a new trace and has no parent.
  assert_eq(parent.parent_span_id, "")
  assert_true(parent.sampled)
  let context : Trace = {
    trace_id: parent.trace_id,
    span_id: parent.span_id,
    sampled: parent.sampled,
  }
  let child = match
    Span::start("child", parent=context, kind=SpanKind::Client) {
    Some(span) => span
    None => fail("system random unavailable")
  }
  assert_eq(child.trace_id, parent.trace_id)
  assert_eq(child.parent_span_id, parent.span_id)
  assert_eq(child.sampled, parent.sampled)
  match child.kind {
    Client => ()
    _ => fail("the requested kind was not applied")
  }
  assert_true(child.span_id != parent.span_id)
}

///|
test "attribute is copy on write" {
  let base = literal_span()
  let marked = base.attribute(
    "db.system",
    AttributeValue::StringValue("postgres"),
  )
  assert_eq(base.attributes.length(), 0)
  assert_eq(marked.attributes.length(), 1)
  let (key, value) = marked.attributes[0]
  assert_eq(key, "db.system")
  match value {
    AttributeValue::StringValue(text) => assert_eq(text, "postgres")
    AttributeValue::IntValue(_) => fail("expected a string attribute")
  }
}

///|
test "finish clamps a backward clock" {
  // An hour in the future survives a slow runner's clock step between the two
  // readings, so finish() must clamp to the start timestamp.
  let now = now_unix_nano()
  let base : Span = {
    ..literal_span(),
    start_unix_nano: now + 3_600_000_000_000L,
    end_unix_nano: 0L,
  }
  let finished = base.finish()
  assert_true(finished.end_unix_nano >= base.start_unix_nano)
  match finished.status {
    Unset => ()
    Failure => fail("finish defaulted to a failure status")
  }
}

///|
test "finish records a failure status" {
  let finished = literal_span().finish(status=SpanStatus::Failure)
  match finished.status {
    Failure => ()
    Unset => fail("failure status was lost")
  }
  assert_true(finished.end_unix_nano >= finished.start_unix_nano)
}
