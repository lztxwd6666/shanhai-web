///|
/// Configuration from the environment.
///
/// A packaged service is configured by its environment, not by editing source.
/// The variables are the four that actually change between deployments; the
/// limits and timeouts keep their code defaults unless overridden.
///
/// | Variable | Meaning |
/// |---|---|
/// | `SHANHAI_HOST` | bind address |
/// | `SHANHAI_PORT` | bind port |
/// | `SHANHAI_MAX_CONNECTIONS` | connection cap |
/// | `SHANHAI_HEAD_TIMEOUT_MS` | head deadline |
/// | `SHANHAI_BODY_TIMEOUT_MS` | body deadline |
/// | `SHANHAI_IDLE_TIMEOUT_MS` | keep-alive idle deadline |
/// | `SHANHAI_REUSE_PORT` | `1` to share the port across processes |
pub fn Config::from_env(base~ : Config) -> Config raise StartError {
  let mut config = base
  match @env.get_env_var("SHANHAI_HOST") {
    Some(v) if v.length() > 0 => config = { ..config, host: v, }
    _ => ()
  }
  match @env.get_env_var("SHANHAI_PORT") {
    Some(v) =>
      config = {
        ..config,
        port: @string.parse_int(v) catch {
          _ => raise StartError("SHANHAI_PORT is not a number: " + v)
        },
      }
    None => ()
  }
  match @env.get_env_var("SHANHAI_MAX_CONNECTIONS") {
    Some(v) =>
      config = {
        ..config,
        max_connections: @string.parse_int(v) catch {
          _ => raise StartError("SHANHAI_MAX_CONNECTIONS is not a number: " + v)
        },
      }
    None => ()
  }
  config = with_env_ms(config, "SHANHAI_HEAD_TIMEOUT_MS", fn(c, ms) {
    { ..c, head_timeout_ms: ms, }
  })
  config = with_env_ms(config, "SHANHAI_BODY_TIMEOUT_MS", fn(c, ms) {
    { ..c, body_timeout_ms: ms, }
  })
  config = with_env_ms(config, "SHANHAI_IDLE_TIMEOUT_MS", fn(c, ms) {
    { ..c, idle_timeout_ms: ms, }
  })
  match @env.get_env_var("SHANHAI_REUSE_PORT") {
    Some(v) => config = { ..config, reuse_port: v == "1" || v == "true", }
    None => ()
  }
  config
}

///|
fn with_env_ms(
  config : Config,
  key : String,
  apply : (Config, Int32) -> Config,
) -> Config raise StartError {
  match @env.get_env_var(key) {
    Some(v) =>
      apply(
        config,
        @string.parse_int(v) catch {
          _ => raise StartError(key + " is not a number: " + v)
        },
      )
    None => config
  }
}
