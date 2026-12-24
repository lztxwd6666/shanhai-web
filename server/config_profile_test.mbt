///|
/// Apply only supplied file fields; programmatic settings are the base.
test "listener profile overlays without modifying its base" {
  let base = Config::new(host="127.0.0.1", port=8123).http2(false)
  let text =
    #|{"port":8084,"max_connections":7,"head_timeout_ms":19,"body_timeout_ms":21,"idle_timeout_ms":33,"shutdown_timeout_ms":0,"reuse_port":true}
  let cfg = Config::from_json(text, base~)
  assert_eq(cfg.port, 8084)
  assert_eq(cfg.max_connections, 7)
  assert_eq(cfg.head_timeout_ms, 19)
  assert_eq(cfg.body_timeout_ms, 21)
  assert_eq(cfg.idle_timeout_ms, 33)
  assert_eq(cfg.shutdown_timeout_ms, 0)
  assert_true(cfg.reuse_port)
  assert_false(cfg.http2)
  assert_eq(cfg.host, base.host)
  assert_eq(base.port, 8123)
  let empty = Config::from_json("{}", base~)
  assert_eq(empty.port, 8123)
  let upper = Config::from_json(
    "{\"max_connections\":2147483647,\"reuse_port\":false}",
    base=cfg,
  )
  assert_eq(upper.max_connections, 2147483647)
  assert_false(upper.reuse_port)
  assert_eq(Config::from_json("{\"port\":65535}", base~).port, 65535)
}

///|
/// A string returned by a diagnostic may end up in the service journal. An
/// unknown field, parser error, or ill-typed value must not repeat input.
test "listener profile rejects invalid input without echoing it" {
  let base = Config::new()
  for
    input in [
      "[]",
      "null",
      "not JSON",
      "{\"private-marker\":17}",
      "{\"port\":\"private-marker\"}",
      "{\"port\":1,\"port\":2}",
      "{\"port\":0}",
      "{\"port\":65536}",
      "{\"port\":65535.00000000000000000001}",
      "{\"port\":1e2}",
      "{\"max_connections\":2147483648}",
      "{\"head_timeout_ms\":false}",
      "{\"body_timeout_ms\":0}",
      "{\"idle_timeout_ms\":-1}",
      "{\"shutdown_timeout_ms\":-1}",
      "{\"reuse_port\":\"true\"}",
      "{\"host\":\"private-marker\"}",
      " ".repeat(8193),
    ] {
    let diagnostic = try {
      ignore(Config::from_json(input, base~))
      ""
    } catch {
      StartError(message) => message
    }
    assert_true(diagnostic != "")
    assert_false(diagnostic.contains("private-marker"))
  }
}

///|
/// Rejected path arguments are never truncated or echoed.
async test "listener profile file rejects empty and NUL paths" {
  for path in ["", "private-marker\u{0}ignored"] {
    let message = try {
      ignore(Config::from_json_file(path, base=Config::new()))
      ""
    } catch {
      StartError(reason) => reason
    }
    assert_eq(message, "invalid listener profile path")
  }
}
