///|
let peer : String =
  #|import http.client
  #|import sys
  #|host, port = sys.argv[1].split(":")
  #|assert host == "127.0.0.1"
  #|conn = http.client.HTTPConnection(host, int(port), timeout=2)
  #|try:
  #|    conn.request("GET", "/report/7?view=brief", headers={"traceparent": "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01"})
  #|    response = conn.getresponse()
  #|    assert (response.version, response.status, response.read(32)) == (11, 200, b"report ready")
  #|finally:
  #|    conn.close()

///|
async fn main {
  let args = @env.args()
  guard args.length() == 2 else { fail("expected owned collector port") }
  let endpoint = "http://127.0.0.1:\{args[1]}"
  let logs = @observe.AccessLogBuffer::new(capacity=1)
  let spans = @observe.SpanBuffer::new(capacity=1)
  let metrics = @observe.Registry::new()
  let app = @web.App::new()
    .try_get("/report/{id}", req => {
      let started = @util.now_millis()
      let response = @web.Response::text("report ready")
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
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(8000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      let result = @process.run(
        "python3",
        ["-I", "-B", "-c", peer, address],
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
      assert_true(
        @observe.export_spans_report(
          spans.drain(),
          config=@observe.ExporterConfig::new(endpoint=endpoint + "/v1/traces"),
        )
        is Accepted,
      )
    })
  })
}
