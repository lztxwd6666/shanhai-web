///|
fn catalog_app(
  buffer : @observe.SpanBuffer,
  registry : @observe.Registry,
) -> @web.App {
  @web.App::new()
  .wrap(@observe.tracing(buffer))
  .wrap(
    @mw.logger_with_trace_context(config=@mw.LoggerConfig::default().json()),
  )
  .wrap(@observe.metrics_with_route_counts(registry))
  .try_get("/catalog/books/{isbn}", _ => @web.Response::text("book available"))
}

///|
let request : String =
  #|import http.client
  #|import sys
  #|
  #|connection = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|try:
  #|    connection.request("GET", "/catalog/books/9780141182803", headers={
  #|        "traceparent": "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  #|    })
  #|    response = connection.getresponse()
  #|    assert response.status == 200
  #|    assert response.read(64) == b"book available"
  #|finally:
  #|    connection.close()

///|
async fn run_request(app : @web.App) -> Unit {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      ignore(
        @process.run(
          "python3",
          ["-I", "-B", "-c", request, address],
          cancel_handler=@process.hard_cancel(),
        ),
      )
    })
  })
}

///|
async fn main {
  let port = @string.parse_int(
    @env.get_env_var("SHANHAI_OBSERVE_FIXTURE_PORT").unwrap_or("0"),
  )
  assert_true(port > 0 && port <= 65535)
  let collector = "http://127.0.0.1:\{port}"
  let buffer = @observe.SpanBuffer::new()
  let registry = @observe.Registry::new()
  run_request(catalog_app(buffer, registry))
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  let trace = @observe.export_spans_report(
    spans,
    config=@observe.ExporterConfig::new(
      endpoint=collector + "/v1/traces",
      service_name="catalog-interop",
    ),
  )
  assert_true(trace is @observe.TraceExportOutcome::Accepted)
  let metrics = @observe.export_metrics_report(
    registry,
    config=@observe.ExporterConfig::new(
      endpoint=collector + "/v1/metrics",
      service_name="catalog-interop",
    ),
  )
  assert_true(metrics is @observe.MetricsExportOutcome::Accepted)
}
