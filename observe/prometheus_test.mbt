///|
test "interleaved counter and gauge labels stay in one family each" {
  let registry = Registry::new()
  registry.inc("requests_total", labels="route=\"/a\"")
  registry.inc("hits_total")
  registry.inc("requests_total", labels="route=\"/b\"")
  registry.inc("requests_total", labels="route=\"/a\"")
  registry.set("queue_depth", 3L, labels="queue=\"fast\"")
  registry.set("workers", 4L)
  registry.set("queue_depth", 2L, labels="queue=\"slow\"")
  let expected =
    #|# TYPE requests_total counter
    #|requests_total{route="/a"} 2
    #|requests_total{route="/b"} 1
    #|# TYPE hits_total counter
    #|hits_total 1
    #|# TYPE queue_depth gauge
    #|queue_depth{queue="fast"} 3
    #|queue_depth{queue="slow"} 2
    #|# TYPE workers gauge
    #|workers 4
    #|
  assert_eq(registry.render_prometheus(), expected)
}

///|
test "each histogram keeps its own buckets under one family declaration" {
  let registry = Registry::new()
  registry.observe("lat", 1L, labels="route=\"/a\"", bounds=[1L])
  registry.observe("wait", 0L, bounds=[])
  registry.observe("lat", 2L, labels="route=\"/b\"", bounds=[1L])
  let expected =
    #|# TYPE lat histogram
    #|lat_bucket{route="/a",le="1"} 1
    #|lat_bucket{route="/a",le="+Inf"} 1
    #|lat_sum{route="/a"} 1
    #|lat_count{route="/a"} 1
    #|lat_bucket{route="/b",le="1"} 0
    #|lat_bucket{route="/b",le="+Inf"} 1
    #|lat_sum{route="/b"} 2
    #|lat_count{route="/b"} 1
    #|# TYPE wait histogram
    #|wait_bucket{le="+Inf"} 1
    #|wait_sum 0
    #|wait_count 1
    #|
  assert_eq(registry.render_prometheus(), expected)
}

///|
async test "a metrics scrape after GET and POST declares the request family once" {
  let registry = Registry::new()
  let app = @web.App::new()
    .wrap(metrics(registry))
    .get("/stream", _ => @web.Response::text("ok"))
  assert_eq(app.handle(metrics_req(@http.Get)).inner().status().code, 200)
  assert_eq(app.handle(metrics_req(@http.Post)).inner().status().code, 405)
  let text = registry.render_prometheus()
  let expected =
    #|# TYPE shanhai_requests_total counter
    #|shanhai_requests_total{method="GET",status="2xx"} 1
    #|shanhai_requests_total{method="POST",status="4xx"} 1
    #|# TYPE shanhai_requests_in_flight gauge
    #|
  assert_true(text.has_prefix(expected))
}

///|
test "custom histogram bounds are sorted and deduplicated before accumulation" {
  let registry = Registry::new()
  let bounds = [50L, 10L, 50L, 100L]
  registry.observe("work_ms", 5L, bounds~)
  // A later observation keeps the bounds chosen when the series was created.
  registry.observe("work_ms", 50L, bounds=[1L])
  registry.observe("work_ms", 150L)
  assert_eq(bounds, [50L, 10L, 50L, 100L])
  let expected =
    #|# TYPE work_ms histogram
    #|work_ms_bucket{le="10"} 1
    #|work_ms_bucket{le="50"} 2
    #|work_ms_bucket{le="100"} 2
    #|work_ms_bucket{le="+Inf"} 3
    #|work_ms_sum 205
    #|work_ms_count 3
    #|
  assert_eq(registry.render_prometheus(), expected)
  assert_eq(registry.histogram("work_ms"), Some([1UL, 1UL, 0UL, 1UL]))
}

///|
test "custom latency bucket examples do not change registry defaults" {
  let extended = latency_buckets
  extended.push(10_000L)
  defer ignore(extended.pop())

  let customized = Registry::new()
  customized.observe("custom_latency_ms", 7000L, bounds=extended)
  assert_true(
    customized
    .render_prometheus()
    .contains("custom_latency_ms_bucket{le=\"10000\"} 1"),
  )

  let default_registry = Registry::new()
  default_registry.observe("default_latency_ms", 7000L)
  let output = default_registry.render_prometheus()
  assert_true(output.contains("default_latency_ms_bucket{le=\"5000\"} 0"))
  assert_true(output.contains("default_latency_ms_bucket{le=\"+Inf\"} 1"))
  assert_false(output.contains("default_latency_ms_bucket{le=\"10000\"}"))
}

///|
test "histogram buckets reuse the optional trailing label separator" {
  let registry = Registry::new()
  registry.observe("wait_ms", 3L, labels="queue=\"fast,local\", \t", bounds=[5L])
  let expected =
    #|# TYPE wait_ms histogram
    #|wait_ms_bucket{queue="fast,local",le="5"} 1
    #|wait_ms_bucket{queue="fast,local",le="+Inf"} 1
    #|wait_ms_sum{queue="fast,local", 	} 3
    #|wait_ms_count{queue="fast,local", 	} 1
    #|
  assert_eq(registry.render_prometheus(), expected)
}
