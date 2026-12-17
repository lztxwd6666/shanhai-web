///|
/// A request with the given headers and target.
fn traced_request(target : String, headers : @http.Headers) -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target~,
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
fn ok_service() -> @web.Service {
  @web.Service::new("ok", _req => @web.Response::text("ok"))
}

///|
/// The context the tracing layer exposed on the request.
fn context_of(req : @web.Request) -> Trace? {
  Trace::of_request(req)
}

///|
/// One attribute value by key.
fn attribute_value(span : Span, key : String) -> AttributeValue? {
  for pair in span.attributes {
    let (name, value) = pair
    if name == key {
      return Some(value)
    }
  }
  None
}

///|
async test "tracing joins an incoming trace and starts a child span" {
  let buffer = SpanBuffer::new()
  let headers = @http.Headers::new()
  headers.add(
    "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  )
  let req = traced_request("/orders/42", headers)
  let response = (tracing(buffer).func)(req, ok_service())
  assert_eq(response.inner().status().code, 200)
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  let span = spans[0]
  assert_eq(span.trace_id, "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_eq(span.parent_span_id, "00f067aa0ba902b7")
  assert_true(span.span_id != "00f067aa0ba902b7")
  match span.kind {
    Server => ()
    _ => fail("the server span has the wrong kind")
  }
  let current = context_of(req).unwrap()
  assert_eq(current.trace_id, span.trace_id)
  assert_eq(current.span_id, span.span_id)
  assert_true(current.sampled)
}

///|
async test "tracing honors an unsampled parent" {
  let buffer = SpanBuffer::new()
  let headers = @http.Headers::new()
  headers.add(
    "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00",
  )
  let req = traced_request("/orders/42", headers)
  let _ = (tracing(buffer).func)(req, ok_service())
  // The parent's decision wins: nothing is recorded.
  assert_eq(buffer.drain().length(), 0)
  let current = context_of(req).unwrap()
  assert_true(!current.sampled)
  assert_eq(current.trace_id, "4bf92f3577b34da6a3ce929d0e0e4736")
  // A new span id still propagates, keeping the chain connected.
  assert_true(current.span_id != "00f067aa0ba902b7")
  assert_true(
    req.extensions().get("traceparent").unwrap_or("").has_suffix("-00"),
  )
}

///|
async test "tracing starts an unsampled root at ratio zero" {
  let buffer = SpanBuffer::new()
  let req = traced_request("/orders/42", @http.Headers::new())
  let _ = (tracing(buffer, sample_ratio=0.0).func)(req, ok_service())
  assert_eq(buffer.drain().length(), 0)
  let current = context_of(req).unwrap()
  assert_true(!current.sampled)
  assert_eq(current.trace_id.length(), 32)
  assert_eq(current.span_id.length(), 16)
  assert_true(
    req.extensions().get("traceparent").unwrap_or("").has_suffix("-00"),
  )
}

///|
async test "tracing records a sampled child even at ratio zero" {
  let buffer = SpanBuffer::new()
  let headers = @http.Headers::new()
  headers.add(
    "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  )
  let req = traced_request("/orders/42", headers)
  let _ = (tracing(buffer, sample_ratio=0.0).func)(req, ok_service())
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  assert_true(spans[0].sampled)
  assert_eq(spans[0].parent_span_id, "00f067aa0ba902b7")
}

///|
async test "tracing rejects duplicate traceparent headers" {
  let buffer = SpanBuffer::new()
  let headers = @http.Headers::new()
  headers.add(
    "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  )
  headers.add(
    "traceparent", "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01",
  )
  let req = traced_request("/orders/42", headers)
  let _ = (tracing(buffer).func)(req, ok_service())
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  // Ambiguity must not pick a parent: this starts a fresh root.
  assert_eq(spans[0].parent_span_id, "")
  assert_true(spans[0].trace_id != "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_true(spans[0].trace_id != "0af7651916cd43dd8448eb211c80319c")
}

///|
async test "tracing propagates tracestate as a list" {
  let buffer = SpanBuffer::new()
  let headers = @http.Headers::new()
  headers.add(
    "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  )
  headers.add("tracestate", "a=1")
  headers.add("tracestate", "b=2")
  let req = traced_request("/orders/42", headers)
  let _ = (tracing(buffer).func)(req, ok_service())
  assert_eq(req.extensions().get("tracestate"), Some("a=1,b=2"))
}

///|
async test "tracing removes tracestate without a valid traceparent" {
  let buffer = SpanBuffer::new()
  let headers = @http.Headers::new()
  headers.add("traceparent", "garbage")
  headers.add("tracestate", "a=1")
  let req = traced_request("/orders/42", headers)
  let _ = (tracing(buffer).func)(req, ok_service())
  assert_eq(req.extensions().get("tracestate"), None)
  // An invalid inbound traceparent means a fresh root, not a rejected request.
  let current = context_of(req).unwrap()
  assert_eq(current.span_id.length(), 16)
}

///|
async test "tracing leaves request-id to logging" {
  let buffer = SpanBuffer::new()
  let layer = tracing(buffer)
  // Unset stays unset.
  let first = traced_request("/a", @http.Headers::new())
  let _ = (layer.func)(first, ok_service())
  assert_eq(first.extensions().get("request-id"), None)
  // A value another middleware set survives untouched.
  let second = traced_request("/b", @http.Headers::new())
  second.extensions().set("request-id", "abc")
  let _ = (layer.func)(second, ok_service())
  assert_eq(second.extensions().get("request-id"), Some("abc"))
  assert_true(Trace::of_request(second) is Some(_))
}

///|
async test "tracing exposes its span through of_request" {
  let buffer = SpanBuffer::new()
  let seen : Array[Trace] = []
  let next = @web.Service::new("probe", req => {
    match Trace::of_request(req) {
      Some(trace) => seen.push(trace)
      None => ()
    }
    @web.Response::text("ok")
  })
  let req = traced_request("/orders/42", @http.Headers::new())
  let _ = (tracing(buffer).func)(req, next)
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  assert_eq(seen.length(), 1)
  assert_eq(seen[0].trace_id, spans[0].trace_id)
  assert_eq(seen[0].span_id, spans[0].span_id)
}

///|
async test "tracing names the span by method and records http attributes" {
  let buffer = SpanBuffer::new()
  // `/a%62` canonicalizes to `/ab`; the attribute must be the canonical path
  // routing saw, not the raw target.
  let req = traced_request("/a%62", @http.Headers::new())
  let _ = (tracing(buffer).func)(req, ok_service())
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  let span = spans[0]
  assert_eq(span.name, "GET")
  match attribute_value(span, "http.request.method") {
    Some(AttributeValue::StringValue(value)) => assert_eq(value, "GET")
    _ => fail("http.request.method is missing or mistyped")
  }
  match attribute_value(span, "url.path") {
    Some(AttributeValue::StringValue(value)) => assert_eq(value, "/ab")
    _ => fail("url.path is missing or mistyped")
  }
  match attribute_value(span, "http.response.status_code") {
    Some(AttributeValue::IntValue(value)) => assert_eq(value, 200L)
    _ => fail("http.response.status_code is missing or mistyped")
  }
}

///|
async test "tracing marks a 5xx response as failure" {
  let server_error = SpanBuffer::new()
  let fail_service = @web.Service::new("boom", _req => {
    @web.Response::text("boom").status(500)
  })
  let first = traced_request("/x", @http.Headers::new())
  let _ = (tracing(server_error).func)(first, fail_service)
  let failed = server_error.drain()
  assert_eq(failed.length(), 1)
  match failed[0].status {
    Failure => ()
    Unset => fail("a 500 was not marked as a failure")
  }
  let not_found = SpanBuffer::new()
  let missing = @web.Service::new("missing", _req => {
    @web.Response::text("missing").status(404)
  })
  let second = traced_request("/y", @http.Headers::new())
  let _ = (tracing(not_found).func)(second, missing)
  let unset = not_found.drain()
  assert_eq(unset.length(), 1)
  match unset[0].status {
    Unset => ()
    Failure => fail("a 404 must not be a failure status")
  }
}

///|
async test "tracing runs inside app dispatch" {
  let buffer = SpanBuffer::new()
  let app = @web.App::new()
  let app = app.wrap(tracing(buffer))
  let app = app.get("/hello", _req => @web.Response::text("hi")) catch {
    _ => fail("route registration failed")
  }
  let req = traced_request("/hello", @http.Headers::new())
  let response = app.handle(req)
  assert_eq(response.inner().status().code, 200)
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  assert_eq(spans[0].name, "GET")
  match attribute_value(spans[0], "url.path") {
    Some(AttributeValue::StringValue(value)) => assert_eq(value, "/hello")
    _ => fail("url.path is missing")
  }
  let current = context_of(req).unwrap()
  assert_eq(current.span_id, spans[0].span_id)
  assert_eq(current.trace_id, spans[0].trace_id)
}

///|
async test "tracing propagates mixed sampling without changing span accounting" {
  let buffer = SpanBuffer::new(capacity=1)
  let seen : Array[String] = []
  let app = @web.App::new()
    .wrap(tracing(buffer, sample_ratio=0.0))
    .try_get("/orders/42", req => {
      seen.push(context_of(req).unwrap().to_header())
      @web.Response::text("handled").status(503)
    })
  let trace_id = "4bf92f3577b34da6a3ce929d0e0e4736"
  let parent_id = "00f067aa0ba902b7"
  for
    i, (flag, sampled, dropped) in [
      (None, false, 0UL),
      (Some("00"), false, 0UL),
      (Some("01"), true, 0UL),
      (Some("00"), false, 0UL),
      (Some("01"), true, 1UL),
    ] {
    let headers = @http.Headers::new()
    if flag is Some(flag_value) {
      headers.add("traceparent", "00-\{trace_id}-\{parent_id}-\{flag_value}")
      headers.add("tracestate", "worker=blue")
    }
    let req = traced_request("/orders/42", headers)
    let response = app.handle(req)
    assert_eq(response.inner().status().code, 503)
    let context = context_of(req).unwrap()
    assert_eq(context.sampled, sampled)
    assert_eq(seen[i], context.to_header())
    assert_eq(buffer.dropped(), dropped)
    if flag is Some(_) {
      assert_eq(context.trace_id, trace_id)
      assert_true(context.span_id != parent_id)
      assert_eq(req.extensions().get("tracestate"), Some("worker=blue"))
    } else {
      assert_eq(req.extensions().get("tracestate"), None)
    }
  }
  assert_eq(seen.length(), 5)
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  assert_eq(spans[0].trace_id, trace_id)
  assert_eq(spans[0].parent_span_id, parent_id)
  assert_eq(spans[0].span_id, Trace::parse(seen[2]).unwrap().span_id)
  assert_eq(spans[0].name, "GET")
  match
    (spans[0].status, attribute_value(spans[0], "http.response.status_code")) {
    (Failure, Some(AttributeValue::IntValue(503L))) => ()
    _ => fail("a sampled response lost its status")
  }
}

///|
async test "tracing records the registered route rather than guessing from the path" {
  let buffer = SpanBuffer::new()
  let layer = tracing(buffer)
  let app = @web.App::new()
    .wrap(layer)
    .group("/archive")
    .get("/notes/{id}", _ => @web.Response::text("note"))
    .done()
  for target in ["/archive/notes/42", "/archive/notes/77"] {
    let response = app.handle(traced_request(target, @http.Headers::new()))
    assert_eq(response.inner().status().code, 200)
  }
  let spans = buffer.drain()
  assert_eq(spans.length(), 2)
  for index, span in spans {
    assert_eq(span.name, "GET")
    guard attribute_value(span, "http.route")
      is Some(AttributeValue::StringValue(route)) else {
      fail("missing registered http.route")
    }
    assert_eq(route, "/archive/notes/{id}")
    let path = if index == 0 {
      "/archive/notes/42"
    } else {
      "/archive/notes/77"
    }
    guard attribute_value(span, "url.path")
      is Some(AttributeValue::StringValue(actual)) else {
      fail("missing concrete url.path")
    }
    assert_eq(actual, path)
  }
  let response = (layer.func)(
    traced_request("/standalone", @http.Headers::new()),
    ok_service(),
  )
  assert_eq(response.inner().status().code, 200)
  let spans = buffer.drain()
  assert_eq(spans.length(), 1)
  assert_true(attribute_value(spans[0], "http.route") is None)
}
