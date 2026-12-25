///|
fn export_limit_field(value : @json.Json, key : String) -> @json.Json raise {
  guard value is @json.Object(fields) && fields.get(key) is Some(child) else {
    fail("missing OTLP field: " + key)
  }
  child
}

///|
fn export_limit_metrics(body : String) -> Array[@json.Json] raise {
  let root = @json.parse(body)
  guard export_limit_field(root, "resourceMetrics") is @json.Array([resource]) &&
    export_limit_field(resource, "scopeMetrics") is @json.Array([scope]) &&
    export_limit_field(scope, "metrics") is @json.Array(metrics) else {
    fail("unexpected OTLP envelope")
  }
  metrics
}

///|
test "OTLP export budget applies per histogram series without losing totals" {
  let registry = Registry::new()
  registry.inc("jobs")
  registry.set("workers", 3L)
  registry.observe("duration", 6L, labels="queue=\"wide\"", bounds=[2L, 4L, 8L])
  registry.observe("duration", 9L, labels="queue=\"wide\"")
  registry.observe("duration", 7L, labels="queue=\"small\"", bounds=[2L, 8L])
  let config = ExporterConfig::new(endpoint="", service_name="worker")
  let now = 1000L
  let public = encode_otlp(registry, service_name="worker", now_unix_nano=now)
  let unlimited = export_limit_metrics(public)
  let capped = export_limit_metrics(
    metrics_export_payload(registry, { ..config, max_points: 2, }, now),
  )
  assert_eq(capped[0], unlimited[0])
  assert_eq(capped[1], unlimited[1])
  let histogram = export_limit_field(capped[2], "histogram")
  let full = export_limit_field(unlimited[2], "histogram")
  assert_eq(
    export_limit_field(histogram, "aggregationTemporality"),
    @json.parse("2"),
  )
  guard export_limit_field(histogram, "dataPoints")
    is @json.Array([@json.Object(wide), small]) &&
    export_limit_field(full, "dataPoints")
    is @json.Array([@json.Object(full_wide), full_small]) else {
    fail("unexpected histogram data points")
  }
  assert_eq(wide.get("count"), Some(@json.Json::string("2")))
  assert_eq(wide.get("sum"), Some(@json.parse("15")))
  assert_eq(wide.get("bucketCounts"), None)
  assert_eq(wide.get("explicitBounds"), None)
  for key in ["attributes", "startTimeUnixNano", "timeUnixNano"] {
    assert_eq(wide.get(key), full_wide.get(key))
  }
  assert_eq(small, full_small)
  assert_eq(export_limit_field(small, "explicitBounds"), @json.parse("[2,8]"))
  assert_eq(metrics_export_payload(registry, config, now), public)
}

///|
test "OTLP export zero finite-bound budget keeps a histogram with only overflow" {
  let registry = Registry::new()
  registry.observe("empty", 4L, bounds=[])
  registry.observe("one", 4L, bounds=[3L])
  let config = ExporterConfig::new(endpoint="")
  let zero = metrics_export_payload(
    registry,
    { ..config, max_points: 0, },
    1000L,
  )
  let negative = metrics_export_payload(
    registry,
    { ..config, max_points: -1, },
    1000L,
  )
  assert_eq(zero, negative)
  let metrics = export_limit_metrics(zero)
  let points = metric => {
    export_limit_field(export_limit_field(metric, "histogram"), "dataPoints")
  }
  guard points(metrics[0]) is @json.Array([empty]) &&
    points(metrics[1]) is @json.Array([@json.Object(one)]) else {
    fail("unexpected histogram data points")
  }
  assert_eq(export_limit_field(empty, "bucketCounts"), @json.parse("[\"1\"]"))
  assert_eq(export_limit_field(empty, "explicitBounds"), @json.parse("[]"))
  assert_eq(one.get("bucketCounts"), None)
  assert_eq(one.get("explicitBounds"), None)
}

///|
test "default OTLP export omits distributions with more than 1000 finite bounds" {
  let registry = Registry::new()
  registry.observe(
    "latency",
    500L,
    bounds=Array::makei(1001, i => i.to_int64()),
  )
  let config = ExporterConfig::new(endpoint="", service_name="worker")
  let now = 1000L
  let capped = metrics_export_payload(registry, config, now)
  let full = encode_otlp(registry, service_name="worker", now_unix_nano=now)
  assert_false(capped.contains("\"bucketCounts\""))
  assert_false(capped.contains("\"explicitBounds\""))
  assert_true(full.contains("\"explicitBounds\""))
  let small_bytes = @utf8.encode(capped).length()
  let full_bytes = @utf8.encode(full).length()
  assert_true(small_bytes < full_bytes)
  println(
    "1001 finite bounds: full=\{full_bytes} bytes, capped=\{small_bytes} bytes",
  )
}

///|
test "OTLP omits only the wire sum of a histogram with negative sample history" {
  let registry = Registry::new()
  let first = "series=\"negative-first\""
  let later = "series=\"negative-later\""
  let positive = "series=\"positive\""
  registry.observe("signed", -2L, labels=first, bounds=[-3L, 5L])
  registry.observe("signed", 8L, labels=first)
  registry.observe("signed", 8L, labels=later, bounds=[-3L, 5L])
  registry.observe("signed", -2L, labels=later)
  registry.observe("signed", 0L, labels=positive, bounds=[-3L, 5L])
  registry.observe("signed", 6L, labels=positive)
  let config = ExporterConfig::new(endpoint="")
  let now = 1000L
  let full = encode_otlp(registry, service_name="shanhai", now_unix_nano=now)
  let capped = metrics_export_payload(
    registry,
    { ..config, max_points: 0, },
    now,
  )
  let metrics = export_limit_metrics(full)
  let capped_metrics = export_limit_metrics(capped)
  guard export_limit_field(
      export_limit_field(metrics[0], "histogram"),
      "dataPoints",
    )
    is @json.Array([@json.Object(a), @json.Object(b), @json.Object(c)]) &&
    export_limit_field(
      export_limit_field(capped_metrics[0], "histogram"),
      "dataPoints",
    )
    is @json.Array([@json.Object(ca), @json.Object(cb), @json.Object(cc)]) else {
    fail("unexpected signed histogram points")
  }
  for point in [a, b, c] {
    assert_eq(point.get("count"), Some(@json.parse("\"2\"")))
    assert_eq(
      point.get("bucketCounts"),
      Some(@json.parse("[\"0\",\"1\",\"1\"]")),
    )
    assert_eq(point.get("explicitBounds"), Some(@json.parse("[-3,5]")))
  }
  for point in [a, b, ca, cb] {
    assert_eq(point.get("sum"), None)
  }
  assert_eq(c.get("sum"), Some(@json.parse("6")))
  assert_eq(cc.get("sum"), Some(@json.parse("6")))
  for point in [ca, cb, cc] {
    assert_eq(point.get("count"), Some(@json.parse("\"2\"")))
    assert_eq(point.get("bucketCounts"), None)
    assert_eq(point.get("explicitBounds"), None)
  }
  guard registry.histogram_snapshot("signed", labels=first) is Some(snapshot) else {
    fail("missing locally retained histogram")
  }
  assert_eq(snapshot.total, 2UL)
  assert_eq(snapshot.sum, 6L)
  assert_eq(snapshot.counts, [0UL, 1UL, 1UL])
  assert_true(
    registry
    .render_prometheus()
    .contains("signed_sum{series=\"negative-first\"} 6\n"),
  )
}

///|
test "a negative sampled histogram keeps its OTLP exemplar after omitting sum" {
  let registry = Registry::new()
  let trace = Trace::{
    trace_id: "0123456789abcdef0123456789abcdef",
    span_id: "0123456789abcdef",
    sampled: true,
  }
  registry.observe_with_exemplar("signed", -2L, trace)
  registry.observe("signed", 2L)
  let body = encode_otlp(
    registry,
    service_name="shanhai",
    now_unix_nano=now_unix_nano(),
  )
  let metrics = export_limit_metrics(body)
  guard export_limit_field(
      export_limit_field(metrics[0], "histogram"),
      "dataPoints",
    )
    is @json.Array([@json.Object(point)]) &&
    point.get("exemplars") is Some(@json.Array([exemplar])) else {
    fail("unexpected signed histogram exemplar")
  }
  assert_eq(point.get("sum"), None)
  assert_eq(export_limit_field(exemplar, "asInt"), @json.Json::string("-2"))
  assert_eq(
    export_limit_field(exemplar, "traceId"),
    @json.Json::string(trace.trace_id),
  )
  assert_eq(
    export_limit_field(exemplar, "spanId"),
    @json.Json::string(trace.span_id),
  )
}
