///|
fn access_request(target : String) -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target~,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
async test "bounded access logs keep only registered patterns and local spans" {
  let logs = AccessLogBuffer::new(capacity=1)
  let spans = SpanBuffer::new()
  let app = @web.App::new()
    .try_get("/report/{id}", _ => @web.Response::text("ready"))
    .wrap(tracing(spans))
    .wrap(access_logs(logs))
  for path in ["/report/7?view=brief", "/report/8"] {
    assert_eq(app.handle(access_request(path)).inner().status().code, 200)
  }
  assert_eq(logs.dropped(), 1UL)
  assert_eq(logs.records.length(), 1)
  let record = logs.records[0]
  assert_eq(record.route, "/report/{id}")
  assert_eq(record.verb, "GET")
  assert_eq(record.status, 200)
  let spans = spans.drain()
  guard record.trace is Some(trace) else { fail("expected local span") }
  assert_eq(trace.trace_id, spans[0].trace_id)
  assert_eq(trace.span_id, spans[0].span_id)
  let text = encode_access_logs(logs.records, "test")
  assert_false(text.contains("/report/7"))
  assert_false(text.contains("view=brief"))
}
