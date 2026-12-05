///|
/// Export a populated registry to an OTLP collector named by
/// `SHANHAI_OTLP_ENDPOINT`. Used by `scripts/load/otlp_check.py` to validate the
/// payload against the OTLP JSON shape with a real HTTP round trip.
async fn main {
  let endpoint = match @env.get_env_var("SHANHAI_OTLP_ENDPOINT") {
    Some(v) => v
    None => {
      eprintln("SHANHAI_OTLP_ENDPOINT is not set")
      return
    }
  }
  let registry = @observe.Registry::new()
  registry.inc("shanhai_requests_total", labels="method=\"GET\",status=\"2xx\"")
  registry.add(
    "shanhai_requests_total",
    41UL,
    labels="method=\"GET\",status=\"2xx\"",
  )
  registry.set("shanhai_connections", 3L)
  registry.observe("shanhai_request_duration_ms", 3L)
  registry.observe("shanhai_request_duration_ms", 42L)
  registry.observe("shanhai_request_duration_ms", 9000L)
  let config = @observe.ExporterConfig::new(
    endpoint~,
    service_name="shanhai-probe",
  )
  @observe.export_metrics(registry, config~) catch {
    err => {
      match err {
        @observe.ExportError::Transport(m) => eprintln("export transport: " + m)
        @observe.ExportError::Encode(m) => eprintln("export encode: " + m)
      }
      return
    }
  }
}
