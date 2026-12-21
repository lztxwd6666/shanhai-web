///|
async test "wire metrics count early responses without double-counting dispatch" {
  let registry = @observe.Registry::new()
  let app = @web.App::new()
    .wrap(@observe.metrics(registry))
    .try_get("/ok", _ => @web.Response::text("ok"))
    .try_post("/limited", _ => @web.Response::text("ok"), body_limit=4L)
  let config = Config::new().request_observer(
    @observe.request_metrics(registry),
  )
  // Early 413: observed by the wire listener, never dispatched to the layer.
  let early = ScriptedTransport::new(
    b"POST /limited HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello",
  )
  let early_transport : &Transport = early
  serve_connection(app, Connection::new(early_transport), config) catch {
    _ => ()
  }
  assert_eq(
    registry.counter_value(
      "shanhai_wire_requests_total",
      labels="method=\"POST\",status=\"4xx\",outcome=\"body_too_large\"",
    ),
    1UL,
  )
  assert_eq(
    registry.counter_value(
      "shanhai_requests_total",
      labels="method=\"POST\",status=\"4xx\"",
    ),
    0UL,
  )
  // Dispatched 200: both families see it under their own metric name, once.
  let normal = ScriptedTransport::new(
    b"GET /ok HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let normal_transport : &Transport = normal
  serve_connection(app, Connection::new(normal_transport), config) catch {
    _ => ()
  }
  assert_eq(
    registry.counter_value(
      "shanhai_wire_requests_total",
      labels="method=\"GET\",status=\"2xx\",outcome=\"completed\"",
    ),
    1UL,
  )
  assert_eq(
    registry.counter_value(
      "shanhai_requests_total",
      labels="method=\"GET\",status=\"2xx\"",
    ),
    1UL,
  )
  let text = registry.render_prometheus()
  assert_true(text.contains("shanhai_wire_request_duration_ms_count 2"))
  assert_true(text.contains("shanhai_request_duration_ms_count 1"))
}
