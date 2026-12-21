///|
fn log_outcome(
  config : LoggerConfig,
  outcome : @web.RequestOutcome,
) -> Array[String] {
  let lines : Array[String] = []
  let observer = logger_observer(config~, emit=line => lines.push(line))
  observer(outcome) catch {
    _ => ()
  }
  lines
}

///|
test "outcome logger formats early responses in text and JSON" {
  let early : @web.RequestOutcome = {
    verb: "",
    path: "",
    status: 408,
    duration_ms: 20L,
    outcome: @web.RequestOutcomeKind::HeadTimeout,
    route_pattern: None,
    peer: Some("203.0.113.9:5555"),
  }
  let text = log_outcome(LoggerConfig::default(), early)
  assert_eq(text.length(), 1)
  assert_eq(text[0], "- - 408 20ms outcome=head_timeout peer=203.0.113.9:5555")
  let json = log_outcome(LoggerConfig::default().json(), early)
  assert_eq(json.length(), 1)
  assert_true(json[0].has_prefix("{\"method\":\"\",\"path\":\"\""), msg=json[0])
  assert_true(json[0].contains("\"outcome\":\"head_timeout\""), msg=json[0])
  assert_true(json[0].contains("\"peer\":\"203.0.113.9:5555\""), msg=json[0])
}

///|
test "outcome logger escapes paths and honors disabled config" {
  let outcome : @web.RequestOutcome = {
    verb: "GET",
    path: "/a\nb\"c",
    status: 404,
    duration_ms: 2L,
    outcome: @web.RequestOutcomeKind::Completed,
    route_pattern: Some("/a\"b"),
    peer: None,
  }
  let lines = log_outcome(LoggerConfig::default(), outcome)
  assert_eq(lines.length(), 1)
  assert_false(lines[0].contains("\n"))
  assert_true(lines[0].contains("\\n"), msg=lines[0])
  assert_true(lines[0].contains("outcome=completed"), msg=lines[0])
  let json = log_outcome(LoggerConfig::default().json(), outcome)
  assert_eq(json.length(), 1)
  assert_false(json[0].contains("\n"))
  assert_true(json[0].contains("\"route_pattern\":\"/a\\\"b\""), msg=json[0])
  let disabled = log_outcome(LoggerConfig::disabled(), outcome)
  assert_eq(disabled.length(), 0)
}
