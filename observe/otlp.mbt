///|
/// The instrumentation scope name every Shanhai signal declares.
let scope_name : String = "shanhai"

///|
/// The scope version. It describes the exporter, not the framework, so the two
/// move independently.
let scope_version : String = "0.1.0"

///|
/// The OTLP `resource` object: the attributes every signal carries.
///
/// Metrics and traces send the same resource, so its shape — including the
/// `service.name` attribute — is built here once.
fn resource_json(service_name : String) -> @json.Json {
  @json.Json::object(
    Map([
      (
        "attributes",
        @json.Json::array([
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
        ]),
      ),
    ]),
  )
}

///|
/// OpenTelemetry OTLP export.
///
/// The registry is plain data, so exporting is an encoder plus an HTTP POST, not
/// a framework change. This implements the OTLP/HTTP JSON encoding for metrics:
/// a `resourceMetrics` envelope containing one `scopeMetrics` for the Shanhai
/// instrumentation scope, with `sum`, `gauge`, and `histogram` data points.
///
/// The wire shape follows the OpenTelemetry protobuf JSON mapping, where 64-bit
/// integers are encoded as JSON strings (a `uint64` above 2^53 would otherwise
/// lose precision in a JSON parser). That detail is the difference between an
/// exporter a collector accepts and one it rejects.
pub(all) struct ExporterConfig {
  /// The complete URL of one OTLP signal, e.g.
  /// `http://127.0.0.1:4318/v1/metrics` or `.../v1/traces`.
  endpoint : String
  /// The `service.name` resource attribute.
  service_name : String
  /// Headers to send (an auth token, for example).
  headers : Array[(String, String)]
  /// Metrics only: how many points a histogram may carry before bounds are
  /// dropped. Ignored by the traces path.
  max_points : Int32
}

///|
pub fn ExporterConfig::new(
  endpoint~ : String,
  service_name~ : String = "shanhai",
) -> ExporterConfig {
  { endpoint, service_name, headers: [], max_points: 1000, }
}

///|
/// Export errors.
#derive(Debug)
pub(all) suberror ExportError {
  /// The collector was unreachable or returned a non-2xx status.
  Transport(String)
  /// The payload could not be encoded (should not happen for a valid registry).
  Encode(String)
}

///|
/// Encode the registry as an OTLP/HTTP JSON body.
///
/// `now_unix_nano` is passed in rather than read from a clock so a test can pin
/// it; production passes `now_unix_nano()`.
pub fn encode_otlp(
  registry : Registry,
  service_name~ : String,
  now_unix_nano~ : Int64,
) -> String {
  let points = []
  for c in registry.counters {
    points.push(
      sum_point(c.name, c.labels, c.value, now_unix_nano, monotonic="sum"),
    )
  }
  for g in registry.gauges {
    points.push(gauge_point(g.name, g.labels, g.value, now_unix_nano))
  }
  for h in registry.histograms {
    points.push(histogram_point(h, now_unix_nano))
  }
  let metrics = []
  for p in points {
    let (name, body) = p
    let map = Map([])
    map["name"] = @json.Json::string(name)
    map["unit"] = @json.Json::string("")
    map["description"] = @json.Json::string("")
    let merged = merge(map, body)
    metrics.push(@json.Json::object(merged))
  }
  let scope = @json.Json::object(
    Map([
      ("name", @json.Json::string(scope_name)),
      ("version", @json.Json::string(scope_version)),
      (
        "scopeMetrics",
        @json.Json::array([
          @json.Json::object(Map([("metrics", @json.Json::array(metrics))])),
        ]),
      ),
    ]),
  )
  let root = @json.Json::object(
    Map([
      (
        "resourceMetrics",
        @json.Json::array([
          @json.Json::object(
            Map([
              ("resource", resource_json(service_name)),
              ("scopeMetrics", scope.get_scope_metrics()),
            ]),
          ),
        ]),
      ),
    ]),
  )
  root.stringify()
}

///|
/// Extract the `scopeMetrics` array from a scope object.
fn Json::get_scope_metrics(self : @json.Json) -> @json.Json {
  match self {
    @json.Object(map) =>
      match map.get("scopeMetrics") {
        Some(v) => v
        None => @json.Json::array([])
      }
    _ => @json.Json::array([])
  }
}

///|
/// Merge `extra` into `base` without mutating either.
fn merge(
  base : Map[String, @json.Json],
  extra : Map[String, @json.Json],
) -> Map[String, @json.Json] {
  let out = Map([])
  for k in base.keys() {
    match base.get(k) {
      Some(v) => out[k] = v
      None => ()
    }
  }
  for k in extra.keys() {
    match extra.get(k) {
      Some(v) => out[k] = v
      None => ()
    }
  }
  out
}

///|
/// A `sum` data point, wrapped in a Sum metric body.
fn sum_point(
  name : String,
  labels : String,
  value : UInt64,
  now_unix_nano : Int64,
  monotonic~ : String,
) -> (String, Map[String, @json.Json]) {
  ignore(monotonic)
  let dp = @json.Json::object(
    Map([
      ("attributes", attribute_set(labels)),
      ("startTimeUnixNano", @json.Json::string("0")),
      // A uint64 becomes a decimal **string** in OTLP JSON so no client loses
      // precision on a value above 2^53.
      ("timeUnixNano", @json.Json::string(now_unix_nano.to_string())),
      ("asInt", @json.Json::string(value.to_string())),
    ]),
  )
  (
    name,
    Map([
      (
        "sum",
        @json.Json::object(
          Map([
            ("dataPoints", @json.Json::array([dp])),
            ("aggregationTemporality", @json.Json::number(2.0)),
            ("isMonotonic", @json.Json::boolean(true)),
          ]),
        ),
      ),
    ]),
  )
}

///|
fn gauge_point(
  name : String,
  labels : String,
  value : Int64,
  now_unix_nano : Int64,
) -> (String, Map[String, @json.Json]) {
  let dp = @json.Json::object(
    Map([
      ("attributes", attribute_set(labels)),
      ("timeUnixNano", @json.Json::string(now_unix_nano.to_string())),
      ("asInt", @json.Json::string(value.to_string())),
    ]),
  )
  (
    name,
    Map([
      (
        "gauge",
        @json.Json::object(Map([("dataPoints", @json.Json::array([dp]))])),
      ),
    ]),
  )
}

///|
/// An explicit-bounds histogram: one data point with cumulative `bucketCounts`
/// and `explicitBounds`, plus `count` and `sum`.
fn histogram_point(
  h : Histogram,
  now_unix_nano : Int64,
) -> (String, Map[String, @json.Json]) {
  // OTLP bucket counts are **non-cumulative**, unlike Prometheus. The registry
  // stores per-bucket counts, so they pass through directly.
  let counts = []
  for c in h.counts {
    counts.push(@json.Json::string(c.to_string()))
  }
  let bounds = []
  for b in h.bounds {
    bounds.push(@json.Json::number(b.to_double()))
  }
  let dp = @json.Json::object(
    Map([
      ("attributes", attribute_set(h.labels)),
      ("startTimeUnixNano", @json.Json::string("0")),
      ("timeUnixNano", @json.Json::string(now_unix_nano.to_string())),
      ("count", @json.Json::string(h.total.to_string())),
      ("sum", @json.Json::number(h.sum.to_double())),
      ("bucketCounts", @json.Json::array(counts)),
      ("explicitBounds", @json.Json::array(bounds)),
    ]),
  )
  (
    h.name,
    Map([
      (
        "histogram",
        @json.Json::object(
          Map([
            ("dataPoints", @json.Json::array([dp])),
            ("aggregationTemporality", @json.Json::number(2.0)),
          ]),
        ),
      ),
    ]),
  )
}

///|
/// Turn a Prometheus-style `k="v",k2="v2"` label string into an OTLP attribute
/// array. Parsing the same string keeps one label syntax across both exporters.
fn attribute_set(labels : String) -> @json.Json {
  let out = []
  if labels.length() > 0 {
    for part in labels.split(",") {
      let trimmed = part.trim()
      let eq = match trimmed.find("=") {
        Some(i) => i
        None => continue
      }
      let key = trimmed[:eq]
      let raw = trimmed[eq + 1:]
      let value = if raw.length() >= 2 &&
        raw.has_prefix("\"") &&
        raw.has_suffix("\"") {
        raw[1:raw.length() - 1]
      } else {
        raw
      }
      out.push(
        @json.Json::object(
          Map([
            ("key", @json.Json::string(key.to_owned())),
            (
              "value",
              @json.Json::object(
                Map([("stringValue", @json.Json::string(value.to_owned()))]),
              ),
            ),
          ]),
        ),
      )
    }
  }
  @json.Json::array(out)
}

///|
/// Milliseconds since the Unix epoch, as OTLP's nanosecond timestamp.
pub fn now_unix_nano() -> Int64 {
  @util.now_millis() * 1000000L
}

///|
/// POST one encoded OTLP/HTTP JSON body to a collector.
///
/// Shared by the metrics and traces exporters so the transport rules live in
/// one place. OTLP/HTTP expects `Content-Type: application/json`; a collector
/// answers 200 with an empty service response.
async fn post_otlp(
  config : ExporterConfig,
  body : String,
) -> Unit raise ExportError {
  let payload = @utf8.encode(body)
  let headers : Map[@net.CaseInsensitiveString, String] = Map([])
  headers[@net.CaseInsensitiveString("Content-Type")] = "application/json"
  // A collector that speaks HTTP/1.1 expects a length; a chunked POST is legal
  // but some collectors reject it, and the length is known here.
  headers[@net.CaseInsensitiveString("Content-Length")] = payload
    .length()
    .to_string()
  for pair in config.headers {
    let (k, v) = pair
    headers[@net.CaseInsensitiveString(k)] = v
  }
  let (response, _) = @net.Client::Client().post_binary(
    config.endpoint,
    payload,
    extra_headers=headers,
  ) catch {
    _ => raise ExportError::Transport("cannot reach " + config.endpoint)
  }
  if response.code < 200 || response.code >= 300 {
    raise ExportError::Transport(
      "collector answered " + response.code.to_string(),
    )
  }
}

///|
/// POST the encoded metrics to a collector.
///
/// `config.endpoint` is the complete metrics signal URL
/// (`.../v1/metrics`); the body is `resourceMetrics` JSON.
pub async fn export_metrics(
  registry : Registry,
  config~ : ExporterConfig,
) -> Unit raise ExportError {
  let body = encode_otlp(
    registry,
    service_name=config.service_name,
    now_unix_nano=now_unix_nano(),
  )
  post_otlp(config, body)
}

///|
test "otlp encodes a counter as a monotonic sum" {
  let r = Registry::new()
  r.inc("hits", labels="route=\"/a\"")
  let body = encode_otlp(
    r,
    service_name="test",
    now_unix_nano=1700000000000000000L,
  )
  assert_true(body.contains("\"resourceMetrics\""))
  assert_true(body.contains("\"name\":\"hits\""))
  assert_true(body.contains("\"sum\""))
  assert_true(body.contains("\"isMonotonic\":true"))
  // The count is a string, per the 64-bit JSON rule.
  assert_true(body.contains("\"asInt\":\"1\""))
  // The label became an attribute.
  assert_true(body.contains("\"key\":\"route\""))
  assert_true(body.contains("\"stringValue\":\"/a\""))
}

///|
test "otlp encodes a histogram with explicit bounds and non-cumulative counts" {
  let r = Registry::new()
  r.observe("lat", 3L)
  r.observe("lat", 30L)
  let body = encode_otlp(r, service_name="test", now_unix_nano=1000L)
  assert_true(body.contains("\"histogram\""))
  assert_true(body.contains("\"explicitBounds\""))
  assert_true(body.contains("\"bucketCounts\""))
  // Two observations, so count is 2.
  assert_true(body.contains("\"count\":\"2\""))
}

///|
test "otlp carries the service name" {
  let r = Registry::new()
  let body = encode_otlp(r, service_name="orders-api", now_unix_nano=1L)
  assert_true(body.contains("\"key\":\"service.name\""))
  assert_true(body.contains("\"stringValue\":\"orders-api\""))
}
