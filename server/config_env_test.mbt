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
