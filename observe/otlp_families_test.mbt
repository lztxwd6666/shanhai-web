///|
fn otlp_field(value : @json.Json, key : String) -> @json.Json raise {
  guard value is @json.Object(fields) && fields.get(key) is Some(child) else {
    fail("missing OTLP field: " + key)
  }
  child
}

///|
test "OTLP groups labeled counter, gauge and histogram points by family" {
  let registry = Registry::new()
  let fast = "queue=\"fast\""
  let slow = "queue=\"slow\""
  registry.add("jobs_total", 2UL, labels=fast)
  registry.inc("scrapes_total")
  registry.add("jobs_total", 3UL, labels=slow)
  registry.set("jobs_in_flight", 4L, labels=fast)
  registry.set("jobs_in_flight", 5L, labels=slow)
  registry.observe("job_duration_ms", 2L, labels=fast, bounds=[3L])
  registry.observe("job_duration_ms", 7L, labels=slow, bounds=[5L, 10L])

  let body = encode_otlp(
    registry,
    service_name="worker",
    now_unix_nano=2_000L,
    start_unix_nano=1_000L,
  )
  let root = @json.parse(body)
  guard otlp_field(root, "resourceMetrics") is @json.Array([resource]) &&
    otlp_field(resource, "scopeMetrics") is @json.Array([scope]) &&
    otlp_field(scope, "metrics") is @json.Array(metrics) else {
    fail("unexpected OTLP envelope")
  }
  assert_eq(metrics.length(), 4, msg=body)
  for metric in metrics {
    assert_eq(otlp_field(metric, "unit"), @json.Json::string(""))
    assert_eq(otlp_field(metric, "description"), @json.Json::string(""))
  }
  assert_eq(
    @json.Json::array(metrics.map(metric => otlp_field(metric, "name"))),
    @json.parse(
      "[\"jobs_total\",\"scrapes_total\",\"jobs_in_flight\",\"job_duration_ms\"]",
    ),
  )

  let sum = otlp_field(metrics[0], "sum")
  let gauge = otlp_field(metrics[2], "gauge")
  let histogram = otlp_field(metrics[3], "histogram")
  assert_eq(otlp_field(sum, "aggregationTemporality"), @json.parse("2"))
  assert_eq(otlp_field(sum, "isMonotonic"), @json.parse("true"))
  assert_eq(otlp_field(histogram, "aggregationTemporality"), @json.parse("2"))

  let expected_sum =
    #|[{"attributes":[{"key":"queue","value":{"stringValue":"fast"}}],"startTimeUnixNano":"1000","timeUnixNano":"2000","asInt":"2"},
    #| {"attributes":[{"key":"queue","value":{"stringValue":"slow"}}],"startTimeUnixNano":"1000","timeUnixNano":"2000","asInt":"3"}]
  let expected_gauge =
    #|[{"attributes":[{"key":"queue","value":{"stringValue":"fast"}}],"timeUnixNano":"2000","asInt":"4"},
    #| {"attributes":[{"key":"queue","value":{"stringValue":"slow"}}],"timeUnixNano":"2000","asInt":"5"}]
  let expected_histogram =
    #|[{"attributes":[{"key":"queue","value":{"stringValue":"fast"}}],"startTimeUnixNano":"1000","timeUnixNano":"2000","count":"1","sum":2,"bucketCounts":["1","0"],"explicitBounds":[3]},
    #| {"attributes":[{"key":"queue","value":{"stringValue":"slow"}}],"startTimeUnixNano":"1000","timeUnixNano":"2000","count":"1","sum":7,"bucketCounts":["0","1","0"],"explicitBounds":[5,10]}]
  assert_eq(otlp_field(sum, "dataPoints"), @json.parse(expected_sum))
  assert_eq(
    gauge,
    @json.Json::object(Map([("dataPoints", @json.parse(expected_gauge))])),
  )
  assert_eq(
    otlp_field(histogram, "dataPoints"),
    @json.parse(expected_histogram),
  )
}
