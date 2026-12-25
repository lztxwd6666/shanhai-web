///|
/// Shared bounded method label for dispatch and wire metrics and OTLP access
/// logs. Unknown or extension methods collapse to `OTHER` so label
/// cardinality stays fixed.
fn observed_method_label(verb : String) -> String {
  for
    known in [
      "GET", "HEAD", "POST", "PUT", "DELETE", "CONNECT", "OPTIONS", "TRACE", "PATCH",
    ] {
    if verb == known {
      return known
    }
  }
  "OTHER"
}

///|
/// Build a wire-level request-outcome observer for
/// `server.Config::request_observer`.
///
/// This counts every completed response, including pre-dispatch early
/// responses (400/408/413/417/431), 404/405/OPTIONS, and completed streaming
/// responses. Metrics use distinct wire-level series:
///
/// - `shanhai_wire_requests_total{method,status,outcome}` (counter)
/// - `shanhai_wire_request_duration_ms` (histogram)
///
/// The dispatch-only `metrics(registry)` layer retains
/// `shanhai_requests_total` and `shanhai_request_duration_ms`; do not sum the
/// two families, because a dispatched request is observed by both when both are
/// installed. Labels are bounded: known methods only and status classes.
pub fn request_metrics(registry : Registry) -> @web.RequestObserver {
  outcome => {
    let verb_label = observed_method_label(outcome.verb)
    let class = (outcome.status / 100).to_string() + "xx"
    let outcome_label = outcome.outcome.label()
    registry.inc(
      "shanhai_wire_requests_total",
      labels="method=\"\{verb_label}\",status=\"\{class}\",outcome=\"\{outcome_label}\"",
    )
    registry.observe("shanhai_wire_request_duration_ms", outcome.duration_ms)
  }
}
