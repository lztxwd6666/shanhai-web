///|
/// Export probe payloads to OTLP collectors:
///
/// - `SHANHAI_OTLP_ENDPOINT` receives the metrics batch (the registry).
/// - `SHANHAI_OTLP_TRACES_ENDPOINT` receives the traces batch (a root span and
///   a child span, so `parentSpanId` is exercised).
///
/// Used by `scripts/load/otlp_check.py` to validate both payloads against the
/// OTLP JSON shape with a real HTTP round trip. Setting neither variable is an
/// error; setting one exports only that signal.
async fn main {
  let reports = @env.get_env_var("SHANHAI_OTLP_REPORTS") is Some("1")
  let metrics_endpoint = @env.get_env_var("SHANHAI_OTLP_ENDPOINT")
  let traces_endpoint = @env.get_env_var("SHANHAI_OTLP_TRACES_ENDPOINT")
  if metrics_endpoint is None && traces_endpoint is None {
    eprintln("SHANHAI_OTLP_ENDPOINT is not set")
    return
  }
  match metrics_endpoint {
    Some(endpoint) => {
      let registry = @observe.Registry::new()
      registry.inc(
        "shanhai_requests_total",
        labels="method=\"GET\",status=\"2xx\"",
      )
      registry.add(
        "shanhai_requests_total",
        41UL,
        labels="method=\"GET\",status=\"2xx\"",
      )
      registry.set("shanhai_connections", 3L)
      registry.observe("shanhai_request_duration_ms", 3L)
      registry.observe("shanhai_request_duration_ms", 42L)
      registry.observe("shanhai_request_duration_ms", 9000L)
      registry.observe("shanhai_temperature", -4L, labels="room=\"signed\"", bounds=[
        -2L, 5L,
      ])
      registry.observe("shanhai_temperature", 7L, labels="room=\"signed\"")
      registry.observe("shanhai_temperature", 0L, labels="room=\"positive\"", bounds=[
        -2L, 5L,
      ])
      registry.observe("shanhai_temperature", 3L, labels="room=\"positive\"")
      let config = @observe.ExporterConfig::new(
        endpoint~,
        service_name="shanhai-probe",
      )
      try {
        if reports {
          guard @observe.export_metrics_report(registry, config~) is Accepted else {
            @env.exit(1)
          }
          println("metrics acknowledgment: accepted")
        } else {
          @observe.export_metrics(registry, config~)
        }
      } catch {
        err => {
          report(err)
          return
        }
      }
    }
    None => ()
  }
  match traces_endpoint {
    Some(endpoint) => {
      let root = match
        @observe.Span::start("GET", kind=@observe.SpanKind::Server) {
        Some(span) => span
        None => {
          eprintln("system random unavailable")
          return
        }
      }
      let root = root
        .attribute(
          "http.request.method",
          @observe.AttributeValue::StringValue("GET"),
        )
        .attribute(
          "url.path",
          @observe.AttributeValue::StringValue("/orders/42"),
        )
        .attribute(
          "http.response.status_code",
          @observe.AttributeValue::IntValue(200L),
        )
        .finish()
      let parent : @observe.Trace = {
        trace_id: root.trace_id,
        span_id: root.span_id,
        sampled: root.sampled,
      }
      let child = match
        @observe.Span::start(
          "db.query",
          parent~,
          kind=@observe.SpanKind::Client,
        ) {
        Some(span) => span
        None => {
          eprintln("system random unavailable")
          return
        }
      }
      let child = child
        .attribute(
          "db.system",
          @observe.AttributeValue::StringValue("postgres"),
        )
        .finish()
      let config = @observe.ExporterConfig::new(
        endpoint~,
        service_name="shanhai-probe",
      )
      try {
        if reports {
          guard @observe.export_spans_report([root, child], config~) is Accepted else {
            @env.exit(1)
          }
          println("traces acknowledgment: accepted")
        } else {
          @observe.export_spans([root, child], config~)
        }
      } catch {
        err => {
          report(err)
          return
        }
      }
    }
    None => ()
  }
}

///|
/// Print an export error to stderr.
fn report(err : @observe.ExportError) -> Unit {
  match err {
    @observe.ExportError::Transport(message) =>
      eprintln("export transport: " + message)
    @observe.ExportError::Encode(message) =>
      eprintln("export encode: " + message)
  }
}
