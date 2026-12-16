///|
async test "trace-aware access logs record the active child in both formats" {
  let trace_id = "4bf92f3577b34da6a3ce929d0e0e4736"
  let parent_id = "00f067aa0ba902b7"
  for json in [false, true] {
    let buffer = @observe.SpanBuffer::new()
    let lines : Array[String] = []
    let config = if json {
      LoggerConfig::default().json()
    } else {
      LoggerConfig::default()
    }
    let app = @web.App::new()
      .wrap(@observe.tracing(buffer))
      .wrap(logger_with_trace_context(config~, emit=line => lines.push(line)))
      .try_get("/orders", _ => @web.Response::text("ok"))
    let headers = @http.Headers::new()
    headers.add("traceparent", "00-\{trace_id}-\{parent_id}-01")
    let req = @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target="/orders",
        version=@http.Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    assert_eq(app.handle(req).inner().status().code, 200)
    let spans = buffer.drain()
    assert_eq(spans.length(), 1)
    assert_eq(lines.length(), 1)
    assert_eq(spans[0].trace_id, trace_id)
    assert_true(spans[0].span_id != parent_id)
    let child = spans[0].span_id
    let suffix = if json {
      ",\"trace_id\":\"\{trace_id}\",\"span_id\":\"\{child}\"}"
    } else {
      " trace_id=\{trace_id} span_id=\{child}"
    }
    assert_true(lines[0].has_suffix(suffix))
  }
}

///|
async test "access logs omit trace fields by default or without context on entry" {
  for mode in ["default", "outside", "header-only"] {
    let buffer = @observe.SpanBuffer::new()
    let lines : Array[String] = []
    let config = LoggerConfig::default().json()
    let emit = line => lines.push(line)
    let logger = if mode == "default" {
      logger_with_emit(config, emit)
    } else {
      logger_with_trace_context(config~, emit~)
    }
    let base = @web.App::new()
    let tracing = @observe.tracing(buffer)
    let app = match mode {
      "default" => base.wrap(tracing).wrap(logger)
      "outside" => base.wrap(logger).wrap(tracing)
      _ => base.wrap(logger)
    }
    let app = app.try_get("/orders", _ => @web.Response::text("ok"))
    let headers = @http.Headers::new()
    headers.add(
      "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    )
    let req = @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target="/orders",
        version=@http.Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    assert_eq(app.handle(req).inner().status().code, 200)
    assert_eq(lines.length(), 1)
    assert_false(lines[0].contains("\"trace_id\""))
    assert_false(lines[0].contains("\"span_id\""))
    assert_eq(
      buffer.drain().length(),
      if mode == "header-only" {
        0
      } else {
        1
      },
    )
  }
}
