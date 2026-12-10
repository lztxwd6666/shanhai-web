///|
test "traceparent round trips" {
  let header = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  let trace = match Trace::parse(header) {
    Some(trace) => trace
    None => fail("a valid traceparent was rejected")
  }
  assert_eq(trace.trace_id, "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_eq(trace.span_id, "00f067aa0ba902b7")
  assert_true(trace.sampled)
  let again = match Trace::parse(trace.to_header()) {
    Some(trace) => trace
    None => fail("to_header produced something parse rejects")
  }
  assert_eq(again.trace_id, trace.trace_id)
  assert_eq(again.span_id, trace.span_id)
  assert_eq(again.sampled, trace.sampled)
  // The serializer always emits version 00.
  assert_true(trace.to_header().has_prefix("00-"))
  // Surrounding optional whitespace is tolerated.
  assert_true(Trace::parse("  " + header + "\t") is Some(_))
}

///|
test "traceparent rejects malformed" {
  let bad : Array[String] = [
    "", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7", // missing flags
     "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01-extra", // 00 + extra
     "00-00000000000000000000000000000000-00f067aa0ba902b7-01", // zero trace id
     "00-4bf92f3577b34da6a3ce929d0e0e4736-0000000000000000-01", // zero span id
     "00-4BF92F3577B34DA6A3CE929D0E0E4736-00f067aa0ba902b7-01", // uppercase trace id
     "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-0A", // uppercase flags
     "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-0", // short flags
     "ff-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01", // reserved version
     "0-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01", // short version
     "00-4bf92f3577b34da6a3ce929d0e0e473-00f067aa0ba902b7-01", // short trace id
     "00-zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz-00f067aa0ba902b7-01", // non-hex trace id
  ]
  for header in bad {
    assert_true(Trace::parse(header) is None, msg=header)
  }
}

///|
test "traceparent accepts future versions with extra fields" {
  let with_extra = "01-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01-future-field"
  let trace = match Trace::parse(with_extra) {
    Some(trace) => trace
    None => fail("a future-version traceparent was rejected")
  }
  assert_eq(trace.trace_id, "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_true(trace.sampled)
  // A future version with exactly four fields is valid too.
  let plain = "01-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00"
  assert_true(Trace::parse(plain) is Some(_))
}

///|
test "traceparent maps the sampled flag" {
  let base = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-"
  let cases : Array[(String, Bool)] = [
    ("00", false),
    ("01", true),
    ("02", false),
    ("03", true),
  ]
  for pair in cases {
    let (flags, sampled) = pair
    let trace = match Trace::parse(base + flags) {
      Some(trace) => trace
      None => fail("a valid flag pair was rejected: " + flags)
    }
    assert_eq(trace.sampled, sampled)
  }
}

///|
test "of_request reads only the extension" {
  let header = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  let headers = @http.Headers::new()
  headers.add("traceparent", header)
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/x",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
  // The request header is valid, but tracing has not run: no context.
  assert_true(Trace::of_request(req) is None)
  req.extensions().set("traceparent", header)
  let trace = match Trace::of_request(req) {
    Some(trace) => trace
    None => fail("the extension was ignored")
  }
  assert_eq(trace.trace_id, "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_eq(trace.span_id, "00f067aa0ba902b7")
  req.extensions().set("traceparent", "garbage")
  assert_true(Trace::of_request(req) is None)
}
