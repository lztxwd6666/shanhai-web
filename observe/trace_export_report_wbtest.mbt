///|
async test "empty trace reporting does not attempt export" {
  let result = export_spans_report([], config=ExporterConfig::new(endpoint=""))
  assert_true(result is TraceExportOutcome::NoSpans)
}

///|
test "trace reporting exposes rejected spans and warning-only acknowledgments" {
  let rejected = b"{\"partialSuccess\":{\"rejectedSpans\":\"9223372036854775807\",\"errorMessage\":\"span limits\"}}"
  match classify_trace_acknowledgment(200, rejected) {
    TraceExportOutcome::PartialSuccess(rejected_spans~, warning~) => {
      assert_eq(rejected_spans, 9223372036854775807L)
      assert_eq(warning, Some("span limits"))
    }
    _ => fail("missing span rejection")
  }
  let warned = b"{\"partialSuccess\":{\"errorMessage\":\"span limits\"}}"
  match classify_trace_acknowledgment(200, warned) {
    TraceExportOutcome::PartialSuccess(rejected_spans~, warning~) => {
      assert_eq(rejected_spans, 0L)
      assert_eq(warning, Some("span limits"))
    }
    _ => fail("missing trace warning")
  }
}

///|
test "OTLP acknowledgment counts cannot cross signal types" {
  let metrics = b"{\"partialSuccess\":{\"rejectedDataPoints\":\"7\"}}"
  let traces = b"{\"partialSuccess\":{\"rejectedSpans\":\"5\"}}"
  assert_true(
    classify_trace_acknowledgment(200, metrics)
    is TraceExportOutcome::UnrecognizedAcknowledgment,
  )
  assert_true(
    classify_metrics_acknowledgment(200, traces)
    is MetricsExportOutcome::UnrecognizedAcknowledgment,
  )
  let both = b"{\"partialSuccess\":{\"rejectedDataPoints\":\"7\",\"rejectedSpans\":\"5\"}}"
  assert_true(
    classify_trace_acknowledgment(200, both)
    is TraceExportOutcome::UnrecognizedAcknowledgment,
  )
}

///|
test "trace reporting distinguishes full and unknown acknowledgments" {
  for
    (status, body) in [
      (200, b""),
      (204, b""),
      (200, b"{}"),
      (200, b"{\"partialSuccess\":{\"rejectedSpans\":0}}"),
    ] {
    assert_true(
      classify_trace_acknowledgment(status, body)
      is TraceExportOutcome::Accepted,
    )
  }
  for
    (status, body) in [
      (202, b""),
      (200, b"{"),
      (200, b"{\"partialSuccess\":{\"rejectedSpans\":\"9223372036854775808\"}}"),
    ] {
    assert_true(
      classify_trace_acknowledgment(status, body)
      is TraceExportOutcome::UnrecognizedAcknowledgment,
    )
  }
}
