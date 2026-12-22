///|
/// The collector acknowledgment for an OTLP metrics export with HTTP success.
/// Do not retry any of these outcomes: the collector may have accepted data.
pub(all) enum MetricsExportOutcome {
  /// Full acceptance or the empty acknowledgment used by older collectors.
  Accepted
  /// Some data points were rejected, or the collector returned a warning.
  PartialSuccess(rejected_data_points~ : Int64, warning~ : String?)
  /// The collector replied with HTTP success but acceptance is unknown.
  UnrecognizedAcknowledgment
}

///|
/// Export metrics and report the collector's acknowledgment, without retrying.
/// HTTP errors retain the same ExportError behavior as export_metrics.
pub async fn export_metrics_report(
  registry : Registry,
  config~ : ExporterConfig,
) -> MetricsExportOutcome raise ExportError {
  let body = metrics_export_payload(registry, config, now_unix_nano())
  let (status, acknowledgment) = post_bounded_otlp_response(
    config,
    @utf8.encode(body),
  )
  guard acknowledgment is Some(bytes) else { return UnrecognizedAcknowledgment }
  classify_metrics_acknowledgment(status, bytes)
}

///|
fn classify_metrics_acknowledgment(
  status : Int32,
  body : Bytes,
) -> MetricsExportOutcome {
  match classify_otlp_acknowledgment(status, body, "rejectedDataPoints") {
    Some((0L, None)) => Accepted
    Some((rejected_data_points, warning)) =>
      PartialSuccess(rejected_data_points~, warning~)
    None => UnrecognizedAcknowledgment
  }
}

///|
/// None means the acknowledgment was not understood. A zero count and no
/// warning means full acceptance. The count key differs by signal.
fn classify_otlp_acknowledgment(
  status : Int32,
  body : Bytes,
  rejected_key : String,
) -> (Int64, String?)? {
  if body.is_empty() && (status == 200 || status == 204) {
    return Some((0L, None))
  }
  guard status == 200 else { return None }
  let json = decode_otlp_acknowledgment(body) catch { _ => return None }
  guard json is @json.Object(fields) else { return None }
  if fields.is_empty() {
    return Some((0L, None))
  }
  guard fields.get("partialSuccess") is Some(@json.Object(partial)) else {
    return None
  }
  let count = partial.get(rejected_key)
  let warning = partial.get("errorMessage")
  let known = (if count is None { 0 } else { 1 }) +
    (if warning is None { 0 } else { 1 })
  guard known == partial.length() else { return None }
  let rejected = match count {
    None => 0L
    Some(value) =>
      match parse_otlp_rejections(value) {
        Some(n) => n
        None => return None
      }
  }
  let warning = match warning {
    None | Some(@json.String("")) => None
    Some(@json.String(message)) => Some(message)
    _ => return None
  }
  Some((rejected, warning))
}

///|
fn decode_otlp_acknowledgment(body : Bytes) -> @json.Json raise {
  @json.parse(@utf8.decode(body), preserve_number_repr=true)
}

///|
/// Parse the JSON decimal text directly so large counts are not rounded.
fn parse_otlp_rejections(value : @json.Json) -> Int64? {
  let literal = match value {
    @json.String(text) | @json.Number(_, repr=Some(text)) => text
    _ => return None
  }
  guard !literal.is_empty() else { return None }
  for c in literal {
    if c < '0' || c > '9' {
      return None
    }
  }
  Some(@string.parse_int64(literal[:])) catch {
    _ => None
  }
}
