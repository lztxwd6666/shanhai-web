///|
/// Environment configuration: a valid value overrides, a bad one is a startup
/// error naming the variable, and an absent one leaves the default.
test "env overrides host and port" {
  @env.set_env_var("SHANHAI_HOST", "0.0.0.0")
  @env.set_env_var("SHANHAI_PORT", "9090")
  let base = Config::new()
  let c = Config::from_env(base~) catch { e => fail(e.to_string()) }
  assert_eq(c.host, "0.0.0.0")
  assert_eq(c.port, 9090)
  @env.unset_env_var("SHANHAI_HOST")
  @env.unset_env_var("SHANHAI_PORT")
}

///|
test "a non-numeric port is a startup error naming the variable" {
  @env.set_env_var("SHANHAI_PORT", "http")
  let r = try {
    ignore(Config::from_env(base=Config::new()))
    ""
  } catch {
    StartError(m) => m
  }
  @env.unset_env_var("SHANHAI_PORT")
  assert_true(r.contains("SHANHAI_PORT"))
}

///|
test "absent variables keep the defaults" {
  @env.unset_env_var("SHANHAI_HOST")
  @env.unset_env_var("SHANHAI_PORT")
  let base = Config::new(host="127.0.0.1", port=1234)
  let c = Config::from_env(base~) catch { _ => fail("env") }
  assert_eq(c.host, "127.0.0.1")
  assert_eq(c.port, 1234)
}

///|
/// `SHANHAI_SHUTDOWN_TIMEOUT_MS` is the one deadline where 0 is valid: it
/// disables the hard drain deadline instead of expiring immediately.
test "shutdown timeout accepts zero and a positive value" {
  clear_env()
  @env.set_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS", "0")
  let zero = Config::from_env(base=Config::new()) catch {
    _ => fail("shutdown timeout 0 was rejected")
  }
  @env.unset_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS")
  assert_eq(zero.shutdown_timeout_ms, 0)
  @env.set_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS", "1234")
  let positive = Config::from_env(base=Config::new()) catch {
    _ => fail("shutdown timeout 1234 was rejected")
  }
  @env.unset_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS")
  assert_eq(positive.shutdown_timeout_ms, 1234)
}

///|
test "a negative shutdown timeout is rejected naming the variable" {
  clear_env()
  @env.set_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS", "-1")
  let msg = from_env_error(Config::new())
  @env.unset_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS")
  assert_eq(msg, "SHANHAI_SHUTDOWN_TIMEOUT_MS must not be negative")
}

///|
test "a non-numeric shutdown timeout names the variable" {
  clear_env()
  @env.set_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS", "http")
  let msg = from_env_error(Config::new())
  @env.unset_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS")
  assert_eq(msg, "SHANHAI_SHUTDOWN_TIMEOUT_MS is not a number: http")
}

///|
test "the shutdown timeout defaults to 30 seconds" {
  clear_env()
  assert_eq(Config::new().shutdown_timeout_ms, 30_000)
  let c = Config::from_env(base=Config::new()) catch {
    _ => fail("absent shutdown timeout was rejected")
  }
  assert_eq(c.shutdown_timeout_ms, 30_000)
  assert_eq(Config::new().shutdown_timeout_ms(0).shutdown_timeout_ms, 0)
}

///|
/// Unset every variable `Config::from_env` reads, so a test starts from a known
/// environment regardless of what ran before it.
fn clear_env() -> Unit {
  @env.unset_env_var("SHANHAI_HOST")
  @env.unset_env_var("SHANHAI_PORT")
  @env.unset_env_var("SHANHAI_MAX_CONNECTIONS")
  @env.unset_env_var("SHANHAI_HEAD_TIMEOUT_MS")
  @env.unset_env_var("SHANHAI_BODY_TIMEOUT_MS")
  @env.unset_env_var("SHANHAI_IDLE_TIMEOUT_MS")
  @env.unset_env_var("SHANHAI_REUSE_PORT")
  @env.unset_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS")
}

///|
/// The `StartError` message `from_env` raises for this base, or `""` on success.
fn from_env_error(base : Config) -> String {
  try {
    ignore(Config::from_env(base~))
    ""
  } catch {
    StartError(m) => m
  }
}

///|
test "port outside 1..65535 is rejected" {
  clear_env()
  for v in ["-1", "0", "65536"] {
    @env.set_env_var("SHANHAI_PORT", v)
    let msg = from_env_error(Config::new())
    @env.unset_env_var("SHANHAI_PORT")
    assert_eq(msg, "SHANHAI_PORT must be between 1 and 65535")
  }
}

///|
test "port bounds are accepted" {
  clear_env()
  @env.set_env_var("SHANHAI_PORT", "1")
  let low = Config::from_env(base=Config::new()) catch {
    _ => fail("port 1 was rejected")
  }
  @env.unset_env_var("SHANHAI_PORT")
  assert_eq(low.port, 1)
  @env.set_env_var("SHANHAI_PORT", "65535")
  let high = Config::from_env(base=Config::new()) catch {
    _ => fail("port 65535 was rejected")
  }
  @env.unset_env_var("SHANHAI_PORT")
  assert_eq(high.port, 65535)
}

///|
test "max_connections must be positive" {
  clear_env()
  for v in ["0", "-1"] {
    @env.set_env_var("SHANHAI_MAX_CONNECTIONS", v)
    let msg = from_env_error(Config::new())
    @env.unset_env_var("SHANHAI_MAX_CONNECTIONS")
    assert_eq(msg, "SHANHAI_MAX_CONNECTIONS must be positive")
  }
  @env.set_env_var("SHANHAI_MAX_CONNECTIONS", "1")
  let c = Config::from_env(base=Config::new()) catch {
    _ => fail("max_connections 1 was rejected")
  }
  @env.unset_env_var("SHANHAI_MAX_CONNECTIONS")
  assert_eq(c.max_connections, 1)
}

///|
test "timeouts must be positive" {
  clear_env()
  for
    name in [
      "SHANHAI_HEAD_TIMEOUT_MS", "SHANHAI_BODY_TIMEOUT_MS", "SHANHAI_IDLE_TIMEOUT_MS",
    ] {
    for v in ["0", "-1"] {
      @env.set_env_var(name, v)
      let msg = from_env_error(Config::new())
      @env.unset_env_var(name)
      assert_eq(msg, name + " must be positive")
    }
  }
  @env.set_env_var("SHANHAI_HEAD_TIMEOUT_MS", "1")
  let head = Config::from_env(base=Config::new()) catch {
    _ => fail("head timeout 1 was rejected")
  }
  @env.unset_env_var("SHANHAI_HEAD_TIMEOUT_MS")
  assert_eq(head.head_timeout_ms, 1)
  @env.set_env_var("SHANHAI_BODY_TIMEOUT_MS", "1")
  let body = Config::from_env(base=Config::new()) catch {
    _ => fail("body timeout 1 was rejected")
  }
  @env.unset_env_var("SHANHAI_BODY_TIMEOUT_MS")
  assert_eq(body.body_timeout_ms, 1)
  @env.set_env_var("SHANHAI_IDLE_TIMEOUT_MS", "1")
  let idle = Config::from_env(base=Config::new()) catch {
    _ => fail("idle timeout 1 was rejected")
  }
  @env.unset_env_var("SHANHAI_IDLE_TIMEOUT_MS")
  assert_eq(idle.idle_timeout_ms, 1)
}

///|
test "empty host keeps the base host" {
  clear_env()
  @env.set_env_var("SHANHAI_HOST", "")
  let c = Config::from_env(base=Config::new(host="10.0.0.1")) catch {
    _ => fail("empty host was rejected")
  }
  @env.unset_env_var("SHANHAI_HOST")
  assert_eq(c.host, "10.0.0.1")
}

///|
test "reuse_port accepts only 1 and true" {
  clear_env()
  for v in ["1", "true"] {
    @env.set_env_var("SHANHAI_REUSE_PORT", v)
    let c = Config::from_env(base=Config::new()) catch {
      _ => fail("reuse_port value was rejected")
    }
    @env.unset_env_var("SHANHAI_REUSE_PORT")
    assert_eq(c.reuse_port, true)
  }
  for v in ["0", "yes", "TRUE", ""] {
    @env.set_env_var("SHANHAI_REUSE_PORT", v)
    let c = Config::from_env(base=Config::new().reuse_port(true)) catch {
      _ => fail("reuse_port value was rejected")
    }
    @env.unset_env_var("SHANHAI_REUSE_PORT")
    assert_eq(c.reuse_port, false)
  }
}

///|
test "absent variables keep defaults for all eight" {
  clear_env()
  let base = Config::new(host="10.0.0.1", port=1234)
    .max_connections(7)
    .head_timeout_ms(11)
    .body_timeout_ms(22)
    .idle_timeout_ms(33)
    .reuse_port(true)
    .shutdown_timeout_ms(44)
  let c = Config::from_env(base~) catch {
    _ => fail("absent variables were rejected")
  }
  assert_eq(c.host, "10.0.0.1")
  assert_eq(c.port, 1234)
  assert_eq(c.max_connections, 7)
  assert_eq(c.head_timeout_ms, 11)
  assert_eq(c.body_timeout_ms, 22)
  assert_eq(c.idle_timeout_ms, 33)
  assert_eq(c.reuse_port, true)
  assert_eq(c.shutdown_timeout_ms, 44)
}

///|
test "non-numeric messages name every variable" {
  clear_env()
  for
    name in [
      "SHANHAI_PORT", "SHANHAI_MAX_CONNECTIONS", "SHANHAI_HEAD_TIMEOUT_MS", "SHANHAI_BODY_TIMEOUT_MS",
      "SHANHAI_IDLE_TIMEOUT_MS",
    ] {
    @env.set_env_var(name, "http")
    let msg = from_env_error(Config::new())
    @env.unset_env_var(name)
    assert_eq(msg, name + " is not a number: http")
  }
}

///|
test "same base and env produce equal fields" {
  clear_env()
  let base = Config::new(host="10.0.0.1", port=1234)
    .max_connections(7)
    .head_timeout_ms(11)
    .body_timeout_ms(22)
    .idle_timeout_ms(33)
    .reuse_port(false)
  @env.set_env_var("SHANHAI_HOST", "0.0.0.0")
  @env.set_env_var("SHANHAI_PORT", "9090")
  @env.set_env_var("SHANHAI_MAX_CONNECTIONS", "2048")
  @env.set_env_var("SHANHAI_HEAD_TIMEOUT_MS", "1000")
  @env.set_env_var("SHANHAI_BODY_TIMEOUT_MS", "2000")
  @env.set_env_var("SHANHAI_IDLE_TIMEOUT_MS", "3000")
  @env.set_env_var("SHANHAI_REUSE_PORT", "true")
  let first = Config::from_env(base~) catch {
    _ => fail("first from_env call was rejected")
  }
  let second = Config::from_env(base~) catch {
    _ => fail("second from_env call was rejected")
  }
  clear_env()
  assert_eq(first.host, second.host)
  assert_eq(first.port, second.port)
  assert_eq(first.max_connections, second.max_connections)
  assert_eq(first.head_timeout_ms, second.head_timeout_ms)
  assert_eq(first.body_timeout_ms, second.body_timeout_ms)
  assert_eq(first.idle_timeout_ms, second.idle_timeout_ms)
  assert_eq(first.reuse_port, second.reuse_port)
  assert_eq(base.host, "10.0.0.1")
  assert_eq(base.port, 1234)
  assert_eq(base.max_connections, 7)
  assert_eq(base.head_timeout_ms, 11)
  assert_eq(base.body_timeout_ms, 22)
  assert_eq(base.idle_timeout_ms, 33)
  assert_eq(base.reuse_port, false)
}
