///|
let peer : String =
  #|import http.client
  #|import sys
  #|host, port = sys.argv[1].split(":")
  #|assert host == "127.0.0.1"
  #|conn = http.client.HTTPConnection(host, int(port), timeout=2)
  #|try:
  #|    conn.request(sys.argv[3], "/report/7?view=brief", headers={"traceparent": "00-0123456789abcdef0123456789abcdef-0123456789abcdef-" + sys.argv[2]})
  #|    response = conn.getresponse()
  #|    assert (response.version, response.status, response.read(32)) == (11, 200, b"report ready")
  #|finally:
  #|    conn.close()

///|
/// Propagate only the app-owned outbound span to the fixed downstream peer.
async fn get_report(
  req : @web.Request,
  downstream : String,
  client : @client.Client,
  spans : @observe.SpanBuffer,
) -> String {
  let request = @client.Request::new(verb="GET", url=downstream)
  let child = @observe.Trace::of_request(req).bind(parent => {
    @observe.Span::start(
      "report.origin",
      parent~,
      kind=@observe.SpanKind::Client,
    )
  })
  let request = match child {
    Some(span) => {
      let context : @observe.Trace = {
        trace_id: span.trace_id,
        span_id: span.span_id,
        sampled: span.sampled,
      }
      request.header("traceparent", context.to_header())
    }
    None => request
  }
  let result = client.send(request)
  if child is Some(span) && span.sampled {
    spans.push(span.finish())
  }
  assert_eq(result.status, 200)
  result.text()
}

///|
async fn main {
  let args = @env.args()
  let (sampled, extension) = match args.length() {
    2 => (true, false)
    3 if args[2] == "--unsampled" => (false, false)
    3 if args[2] == "--propfind" => (true, true)
    _ =>
      fail(
        "expected owned collector port and optional --unsampled or --propfind",
      )
  }
  let verb : @http.Method = if extension { Extension("PROPFIND") } else { Get }
  let sampling_flag = if sampled { "01" } else { "00" }
  let endpoint = "http://127.0.0.1:\{args[1]}"
  let logs = @observe.AccessLogBuffer::new(capacity=1)
  let spans = @observe.SpanBuffer::new(capacity=2)
  let (client, downstream) = match
    @env.get_env_var("SHANHAI_OTLP_HTTPS_PEER_PORT") {
    Some(port) => {
      guard !port.is_empty() &&
        port.iter().all(c => c >= '0' && c <= '9') &&
        @env.get_env_var("SHANHAI_OTLP_HTTPS_PEER_CA") is Some(root) else {
        fail("expected verified localhost HTTPS fixture configuration")
      }
      (
        @client.Client::new().tls_root(root),
        "https://localhost:" + port + "/report-source",
      )
    }
    None => (@client.Client::new(), endpoint + "/report-source")
  }
  defer client.close()
  let metrics = @observe.Registry::new()
  let app = @web.App::new()
    .try_route(verb, "/report/{id}", req => {
      let text = get_report(req, downstream, client, spans)
      let started = @util.now_millis()
      let response = @web.Response::text(text)
      let elapsed = (@util.now_millis() - started).max(0L)
      metrics.observe("report_render_ms", elapsed)
      metrics.inc("reports_received_total")
      if @observe.Trace::of_request(req) is Some(trace) {
        metrics.inc_with_exemplar("reports_ready_total", trace)
        metrics.observe_with_exemplar(
          "report_render_sampled_ms", elapsed, trace,
        )
      } else {
        metrics.inc("reports_ready_total")
        metrics.observe("report_render_sampled_ms", elapsed)
      }
      response
    })
    .wrap(@observe.tracing(spans))
    .wrap(@observe.access_logs(logs))
  let app = if extension {
    app.wrap(@observe.metrics_with_route_counts(metrics))
  } else {
    app
  }
  let config = if extension {
    @server.Config::new().request_observer(@observe.request_metrics(metrics))
  } else {
    @server.Config::new()
  }
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(8000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, config),
        no_wait=true,
      )
      let result = @process.run(
        "python3",
        ["-I", "-B", "-c", peer, address, sampling_flag, verb.text()],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(result.exit_code, 0)
      let config = @observe.ExporterConfig::new(endpoint=endpoint + "/v1/logs")
      assert_true(@observe.export_access_logs(logs, config~) is Accepted)
      assert_true(
        @observe.export_metrics_report(
          metrics,
          config=@observe.ExporterConfig::new(endpoint=endpoint + "/v1/metrics"),
        )
        is Accepted,
      )
      assert_true(@observe.export_access_logs(logs, config~) is NoLogs)
      let trace_export = @observe.export_spans_report(
        spans.drain(),
        config=@observe.ExporterConfig::new(endpoint=endpoint + "/v1/traces"),
      )
      if sampled {
        assert_true(trace_export is Accepted)
      } else {
        assert_true(trace_export is NoSpans)
      }
    })
  })
}
