///|
test "TCP listener preflight uses the effective numeric endpoint" {
  Config::new(host="127.0.0.1", port=0).check_tcp_listener()
  Config::new(host="[::1]", port=65535).check_tcp_listener()
  Config::new(host="0.0.0.0").check_tcp_listener()
  for
    config in [
      Config::new(host="localhost"),
      Config::new(port=65536),
      Config::new(port=-1),
      Config::new().max_connections(0),
      Config::new().head_timeout_ms(-1),
      Config::new().body_timeout_ms(0),
      Config::new().idle_timeout_ms(0),
    ] {
    let rejected = try {
      config.check_tcp_listener()
      false
    } catch {
      StartError(_) => true
    }
    assert_true(rejected)
  }
}

///|
test "TCP preflight follows overrides without restricting generic host config" {
  clear_env()
  let base = Config::new(host="localhost", port=0)
  let unchanged = Config::from_env(base~)
  assert_eq(unchanged.host, "localhost")
  @env.set_env_var("SHANHAI_HOST", "127.0.0.1")
  @env.set_env_var("SHANHAI_MAX_CONNECTIONS", "1")
  defer clear_env()
  let effective = Config::from_env(base=base.max_connections(0))
  effective.check_tcp_listener()
  assert_eq(effective.port, 0)
}

///|
test "TCP hostname failure explains accepted numeric listen host syntax" {
  let message = try {
    Config::new(host="localhost").check_tcp_listener()
    ""
  } catch {
    StartError(message) => message
  }
  assert_true(message.contains("bad listen address"))
  assert_true(message.contains("numeric IPv4"))
  assert_true(message.contains("[::1]"))
}
