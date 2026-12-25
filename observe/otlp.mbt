///|
/// The instrumentation scope name every Shanhai signal declares.
let scope_name : String = "shanhai"

///|
/// The scope version. It describes the exporter, not the framework, so the two
/// move independently.
let scope_version : String = "0.1.0"

///|
/// The same instrumentation scope identifies metric and trace batches.
fn instrumentation_scope_json() -> @json.Json {
  @json.Json::object(
    Map([
      ("name", @json.Json::string(scope_name)),
      ("version", @json.Json::string(scope_version)),
    ]),
  )
}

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
/// The wire shape follows the OpenTelemetry protobuf JSON mapping: 64-bit
/// integer fields are decimal JSON strings to preserve precision.
pub(all) struct ExporterConfig {
  /// The complete URL of one OTLP signal, e.g.
  /// `http://127.0.0.1:4318/v1/metrics` or `.../v1/traces`.
  endpoint : String
  /// The `service.name` resource attribute.
  service_name : String
  /// Headers to send (an auth token, for example).
  headers : Array[(String, String)]
  /// Metrics only: maximum finite bounds per histogram series (default 1000).
  /// A larger distribution is omitted while count and any valid sum are retained.
  /// Negative limits act as zero. Ignored by the traces path.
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
  start_unix_nano? : Int64,
) -> String {
  encode_otlp_payload(
    registry,
    service_name~,
    now_unix_nano~,
    start_unix_nano?,
    max_points=None,
  )
}

///|
fn encode_otlp_payload(
  registry : Registry,
  service_name~ : String,
  now_unix_nano~ : Int64,
  start_unix_nano? : Int64,
  max_points~ : Int32?,
) -> String {
  // A data point's `startTimeUnixNano` is the start of the interval its value
  // covers, not 0: a collector computes a rate from (value, time-start), and a
  // zero start reads as "never began". When the caller does not know it (a
  // counter created earlier), the export time is the honest lower bound.
  // The caller may name the interval start; otherwise the registry's own
  // creation time is the honest lower bound, and the export time is the last
  // resort. A zero start reads as "never began" to a collector.
  let start = match start_unix_nano {
    Some(t) if t > 0L && t <= now_unix_nano => t
    _ =>
      if registry.created_unix_nano > 0L &&
        registry.created_unix_nano <= now_unix_nano {
        registry.created_unix_nano
      } else {
        now_unix_nano
      }
  }
  let metrics = []
  collect_metric_families(metrics, "sum", registry.counters, c => c.name, c => {
    sum_point(c, start, now_unix_nano)
  })
  collect_metric_families(metrics, "gauge", registry.gauges, g => g.name, g => {
    gauge_point(g.labels, g.value, now_unix_nano)
  })
  collect_metric_families(
    metrics,
    "histogram",
    registry.histograms,
    h => h.name,
    h => histogram_point(h, start, now_unix_nano, max_points),
  )
  let scope_metrics = @json.Json::object(
    Map([
      ("scope", instrumentation_scope_json()),
      ("metrics", @json.Json::array(metrics)),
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
              ("scopeMetrics", @json.Json::array([scope_metrics])),
            ]),
          ),
        ]),
      ),
    ]),
  )
  root.stringify()
}

///|
/// The label sets of one metric are separate data points, not separate
/// Metric objects. Each call handles one point type and intrinsic properties.
fn[T] collect_metric_families(
  metrics : Array[@json.Json],
  kind : String,
  series : Array[T],
  name_of : (T) -> String,
  point_of : (T) -> @json.Json,
) -> Unit {
  let families : Map[String, Array[@json.Json]] = Map([])
  for item in series {
    families.get_or_init(name_of(item), () => []).push(point_of(item))
  }
  for name, points in families {
    let body = Map([("dataPoints", @json.Json::array(points))])
    if kind == "sum" || kind == "histogram" {
      body["aggregationTemporality"] = @json.Json::number(2.0)
    }
    if kind == "sum" {
      body["isMonotonic"] = @json.Json::boolean(true)
    }
    metrics.push(
      @json.Json::object(
        Map([
          ("name", @json.Json::string(name)),
          ("unit", @json.Json::string("")),
          ("description", @json.Json::string("")),
          (kind, @json.Json::object(body)),
        ]),
      ),
    )
  }
}

///|
/// One cumulative sum data point.
fn sum_point(
  counter : Counter,
  start_unix_nano : Int64,
  now_unix_nano : Int64,
) -> @json.Json {
  let value = counter.value
  // NumberDataPoint.asInt is signed. Keep its exact decimal encoding when
  // possible; wider unsigned totals can only travel as rounded doubles.
  let value_field = if value <= 9223372036854775807UL {
    ("asInt", @json.Json::string(value.to_string()))
  } else {
    ("asDouble", @json.Json::number(value.to_double()))
  }
  let fields = Map([
    ("attributes", attribute_set(counter.labels)),
    ("startTimeUnixNano", @json.Json::string(start_unix_nano.to_string())),
    ("timeUnixNano", @json.Json::string(now_unix_nano.to_string())),
    value_field,
  ])
  if counter.exemplar is Some((trace, time)) {
    set_integer_exemplar(
      fields, trace, time, 1L, start_unix_nano, now_unix_nano,
    )
  }
  @json.Json::object(fields)
}

///|
fn set_integer_exemplar(
  fields : Map[String, @json.Json],
  trace : Trace,
  time : Int64,
  value : Int64,
  start : Int64,
  end : Int64,
) -> Unit {
  if time > 0L && time >= start && time <= end {
    fields["exemplars"] = @json.Json::array([
      @json.Json::object(
        Map([
          ("asInt", @json.Json::string(value.to_string())),
          ("timeUnixNano", @json.Json::string(time.to_string())),
          ("traceId", @json.Json::string(trace.trace_id)),
          ("spanId", @json.Json::string(trace.span_id)),
        ]),
      ),
    ])
  }
}

///|
fn gauge_point(
  labels : String,
  value : Int64,
  now_unix_nano : Int64,
) -> @json.Json {
  // The gauge is a value at an instant; it has no start time.
  @json.Json::object(
    Map([
      ("attributes", attribute_set(labels)),
      ("timeUnixNano", @json.Json::string(now_unix_nano.to_string())),
      ("asInt", @json.Json::string(value.to_string())),
    ]),
  )
}

///|
/// One cumulative histogram point with non-cumulative per-bucket counts.
fn histogram_point(
  h : Histogram,
  start_unix_nano : Int64,
  now_unix_nano : Int64,
  max_points : Int32?,
) -> @json.Json {
  let fields = Map([
    ("attributes", attribute_set(h.labels)),
    ("startTimeUnixNano", @json.Json::string(start_unix_nano.to_string())),
    ("timeUnixNano", @json.Json::string(now_unix_nano.to_string())),
    ("count", @json.Json::string(h.total.to_string())),
  ])
  // HistogramDataPoint.sum is optional and assumes nonnegative observations.
  // A net positive total does not restore a monotonic signed series.
  if !h.has_negative_sample {
    fields["sum"] = @json.Json::number(h.sum.to_double())
  }
  if h.exemplar is Some((trace, time, value)) {
    set_integer_exemplar(
      fields, trace, time, value, start_unix_nano, now_unix_nano,
    )
  }
  // A distribution-free OTLP point omits both arrays.
  if max_points is Some(limit) && h.bounds.length() > limit {
    return @json.Json::object(fields)
  }
  // Distinct integer bounds can collapse when projected to wire Doubles.
  let explicit_bounds = []
  let mut previous : Double? = None
  for bound in h.bounds {
    let projected = bound.to_double()
    if previous is Some(value) && projected <= value {
      return @json.Json::object(fields)
    }
    explicit_bounds.push(@json.Json::number(projected))
    previous = Some(projected)
  }
  // OTLP counts are non-cumulative, just as stored in the registry.
  fields["bucketCounts"] = @json.Json::array(
    h.counts.map(c => @json.Json::string(c.to_string())),
  )
  fields["explicitBounds"] = @json.Json::array(explicit_bounds)
  @json.Json::object(fields)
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
/// one place. Legacy exporters ignore the acknowledgment.
async fn post_otlp_response(
  config : ExporterConfig,
  body : String,
) -> (Int32, @net.MessageBody) raise ExportError {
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
  let (response, acknowledgment) = @net.Client::Client().post_binary(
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
  (response.code, acknowledgment)
}

///|
/// An oversized acknowledgment is unusable, but HTTP success may already
/// mean the record was stored. Never read or retry the rest of that response.
async fn post_bounded_otlp_response(
  config : ExporterConfig,
  payload : Bytes,
  own_headers~ : Bool = false,
) -> (Int32, Bytes?) raise ExportError {
  let headers = Map([])
  headers[@net.CaseInsensitiveString("Content-Type")] = "application/json"
  headers[@net.CaseInsensitiveString("Content-Length")] = payload
    .length()
    .to_string()
  for pair in config.headers {
    let key = @net.CaseInsensitiveString(pair.0)
    let framing = key == @net.CaseInsensitiveString("Content-Type") ||
      key == @net.CaseInsensitiveString("Content-Length")
    if !own_headers || !framing {
      headers[key] = pair.1
    }
  }
  let client = @net.Client::Client()
  defer client.close()
  let conn = client.request_stream(Post, config.endpoint, extra_headers=headers) catch {
    _ => raise ExportError::Transport("cannot reach collector")
  }
  defer conn.close()
  let response = try {
    conn.write(payload[:])
    conn.end_request()
  } catch {
    _ =>
      raise ExportError::Transport("collector did not return an acknowledgment")
  }
  if response.code < 200 || response.code >= 300 {
    raise ExportError::Transport(
      "collector answered " + response.code.to_string(),
    )
  }
  let bytes : FixedArray[Byte] = FixedArray::make(4097, b'\x00')
  let mut used = 0
  while used < bytes.length() {
    let n = conn.read_into(bytes.mut_view(start=used)) catch {
      _ =>
        raise ExportError::Transport(
          "collector acknowledgment could not be read",
        )
    }
    if n == 0 {
      return (response.code, Some(Bytes::from_array(bytes)[:used].to_owned()))
    }
    used += n
  }
  (response.code, None)
}

///|
/// Post one body using the legacy status-only contract.
async fn post_otlp(
  config : ExporterConfig,
  body : String,
) -> Unit raise ExportError {
  ignore(post_otlp_response(config, body))
}

///|
fn metrics_export_payload(
  registry : Registry,
  config : ExporterConfig,
  now_unix_nano : Int64,
) -> String {
  encode_otlp_payload(
    registry,
    service_name=config.service_name,
    now_unix_nano~,
    max_points=Some(config.max_points.max(0)),
  )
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
  let body = metrics_export_payload(registry, config, now_unix_nano())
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
  // A cumulative sum must name when accumulation began. It used to be "0",
  // which told a collector the series had been running since 1970.
  assert_false(body.contains("\"startTimeUnixNano\":\"0\""))
  assert_true(body.contains("\"startTimeUnixNano\""))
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

///|
test "startTimeUnixNano is a real interval start, not zero" {
  // W19: a collector computes a rate from (value, time - start); a zero start
  // reads as "the interval never began". The start must be a real timestamp no
  // later than the export time.
  let r = Registry::new()
  r.inc("hits")
  r.observe("lat", 3L)
  let body = encode_otlp(
    r,
    service_name="test",
    now_unix_nano=2000L,
    start_unix_nano=1000L,
  )
  assert_false(body.contains("\"startTimeUnixNano\":\"0\""), msg=body)
  assert_true(body.contains("\"startTimeUnixNano\":\"1000\""), msg=body)
  assert_true(body.contains("\"timeUnixNano\":\"2000\""), msg=body)
}

///|
test "a missing or future start falls back to the export time" {
  let r = Registry::new()
  r.inc("hits")
  let body = encode_otlp(r, service_name="t", now_unix_nano=500L)
  assert_true(body.contains("\"startTimeUnixNano\":\"500\""), msg=body)
  assert_false(body.contains("\"startTimeUnixNano\":\"0\""), msg=body)
  // A start after the export time is nonsense and must not be emitted.
  let body2 = encode_otlp(
    r,
    service_name="t",
    now_unix_nano=500L,
    start_unix_nano=900L,
  )
  assert_true(body2.contains("\"startTimeUnixNano\":\"500\""), msg=body2)
}

///|
test "otlp exports strictly increasing custom histogram bounds" {
  let registry = Registry::new()
  registry.observe("work_ms", 5L, bounds=[50L, 10L, 50L, 100L])
  registry.observe("work_ms", 50L)
  registry.observe("work_ms", 150L)
  let body = encode_otlp(registry, service_name="test", now_unix_nano=1000L)
  assert_true(body.contains("\"explicitBounds\":[10,50,100]"), msg=body)
  assert_true(
    body.contains("\"bucketCounts\":[\"1\",\"1\",\"0\",\"1\"]"),
    msg=body,
  )
}

///|
test "otlp histogram falls back when adjacent integer bounds round together" {
  let registry = Registry::new()
  registry.observe("bytes", 1L, bounds=[9007199254740992L, 9007199254740993L])
  let body = encode_otlp(registry, service_name="test", now_unix_nano=1000L)
  assert_false(body.contains("\"explicitBounds\""), msg=body)
  assert_false(body.contains("\"bucketCounts\""), msg=body)
  assert_true(body.contains("\"count\":\"1\""), msg=body)
  assert_true(body.contains("\"sum\":1"), msg=body)

  let distinct = Registry::new()
  distinct.observe("bytes", 1L, bounds=[9007199254740992L, 9007199254740994L])
  let body = encode_otlp(distinct, service_name="test", now_unix_nano=1000L)
  assert_true(body.contains("\"explicitBounds\""), msg=body)
  assert_true(body.contains("\"bucketCounts\":[\"1\",\"0\",\"0\"]"), msg=body)
}

///|
test "OTLP metrics carry the instrumentation scope beside their series" {
  let registry = Registry::new()
  registry.inc("jobs_total")
  let body = encode_otlp(
    registry,
    service_name="warehouse",
    now_unix_nano=1_000L,
  )
  assert_true(
    body.contains(
      (
        #|"scopeMetrics":[{"scope":{"name":"shanhai","version":"0.1.0"},"metrics":[{"name":"jobs_total"
      ),
    ),
    msg=body,
  )
}

///|
test "a counter exemplar keeps the latest sampled input, not the total" {
  let r = Registry::new()
  let trace = Trace::{
    trace_id: "0123456789abcdef0123456789abcdef",
    span_id: "0123456789abcdef",
    sampled: true,
  }
  let newer = { ..trace, span_id: "0123456789abcdea", }
  r.inc_with_exemplar("reports", trace)
  r.inc_with_exemplar("reports", newer)
  r.inc_with_exemplar("reports", { ..trace, sampled: false, })
  r.inc("reports")
  let body = encode_otlp(r, service_name="test", now_unix_nano=now_unix_nano())
  assert_true(body.contains("\"asInt\":\"4\""))
  assert_true(body.contains("\"asInt\":\"1\""))
  assert_true(body.contains("\"spanId\":\"0123456789abcdea\""))
  assert_false(body.contains("\"spanId\":\"0123456789abcdef\""))
  assert_false(r.render_prometheus().contains(newer.span_id))
}

///|
test "histogram exemplar retains the latest measurement, not aggregate sum" {
  let r = Registry::new()
  let trace = Trace::{
    trace_id: "0123456789abcdef0123456789abcdef",
    span_id: "0123456789abcdef",
    sampled: true,
  }
  r.observe_with_exemplar("work_ms", 4L, trace)
  r.observe_with_exemplar("work_ms", 12L, trace)
  r.observe_with_exemplar("work_ms", 7L, { ..trace, sampled: false, })
  r.observe("work_ms", 3L)
  let body = encode_otlp(r, service_name="test", now_unix_nano=now_unix_nano())
  assert_true(body.contains("\"count\":\"4\""))
  assert_true(body.contains("\"asInt\":\"12\""))
  assert_false(body.contains("\"asInt\":\"26\""))
  assert_false(r.render_prometheus().contains(trace.span_id))
}
