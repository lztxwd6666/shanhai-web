///|
fn wire_outcome(
  verb : String,
  path : String,
  status : Int32,
  duration_ms : Int64,
  outcome : @web.RequestOutcomeKind,
) -> @web.RequestOutcome {
  {
    verb,
    path,
    status,
    duration_ms,
    outcome,
    route_pattern: if outcome is @web.RequestOutcomeKind::Completed {
      Some("/ok")
    } else {
      None
    },
    peer: Some("203.0.113.9:5555"),
  }
}

///|
test "wire request metrics cover early responses with bounded labels" {
  let registry = Registry::new()
  let observer = request_metrics(registry)
  for
    outcome in [
      wire_outcome("GET", "/ok", 200, 3L, @web.RequestOutcomeKind::Completed),
      wire_outcome(
        "POST",
        "/limited",
        413,
        1L,
        @web.RequestOutcomeKind::BodyTooLarge,
      ),
      wire_outcome("", "", 408, 20L, @web.RequestOutcomeKind::HeadTimeout),
      wire_outcome(
        "PROPFIND",
        "/x",
        404,
        2L,
        @web.RequestOutcomeKind::Completed,
      ),
    ] {
    observer(outcome) catch {
      _ => fail("observer raised")
    }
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
      "shanhai_wire_requests_total",
      labels="method=\"POST\",status=\"4xx\",outcome=\"body_too_large\"",
    ),
    1UL,
  )
  assert_eq(
    registry.counter_value(
      "shanhai_wire_requests_total",
      labels="method=\"OTHER\",status=\"4xx\",outcome=\"head_timeout\"",
    ),
    1UL,
  )
  assert_eq(
    registry.counter_value(
      "shanhai_wire_requests_total",
      labels="method=\"OTHER\",status=\"4xx\",outcome=\"completed\"",
    ),
    1UL,
  )
  // The dispatch-only layer series stays untouched.
  assert_eq(registry.counter_value("shanhai_requests_total"), 0UL)
  let text = registry.render_prometheus()
  assert_true(text.contains("shanhai_wire_requests_total"))
  assert_true(text.contains("shanhai_wire_request_duration_ms_count 4"))
}
