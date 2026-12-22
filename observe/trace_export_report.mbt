///|
/// The result of a trace export. None of these outcomes requires retrying:
/// after an HTTP success the collector may already have written spans.
pub(all) enum TraceExportOutcome {
  /// An empty batch did not contact a collector.
  NoSpans
  /// Full acceptance or an empty acknowledgment from an older collector.
  Accepted
  /// Some spans were rejected, or the collector returned a warning.
  PartialSuccess(rejected_spans~ : Int64, warning~ : String?)
  /// The collector replied with HTTP success but acceptance is unknown.
  UnrecognizedAcknowledgment
}

///|
/// Export traces and report the collector acknowledgment without retrying.
/// As with export_spans, only an empty input array skips the request.
pub async fn export_spans_report(
  spans : Array[Span],
  config~ : ExporterConfig,
) -> TraceExportOutcome raise ExportError {
  if spans.is_empty() {
    return NoSpans
  }
  let body = encode_otlp_traces(spans, service_name=config.service_name)
  let (status, acknowledgment) = post_bounded_otlp_response(
    config,
    @utf8.encode(body),
  )
  guard acknowledgment is Some(bytes) else { return UnrecognizedAcknowledgment }
  classify_trace_acknowledgment(status, bytes)
}

///|
fn classify_trace_acknowledgment(
  status : Int32,
  body : Bytes,
) -> TraceExportOutcome {
  match classify_otlp_acknowledgment(status, body, "rejectedSpans") {
    Some((0L, None)) => Accepted
    Some((rejected_spans, warning)) => PartialSuccess(rejected_spans~, warning~)
    None => UnrecognizedAcknowledgment
  }
}
