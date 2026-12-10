///|
/// Configuration from the environment.
///
/// A packaged service is configured by its environment, not by editing source.
/// Only the variables below actually change between deployments; the limits
/// and timeouts keep their code defaults unless overridden.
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
/// | `SHANHAI_SHUTDOWN_TIMEOUT_MS` | hard drain deadline; `0` disables it |
pub fn Config::from_env(base~ : Config) -> Config raise StartError {
  let mut config = base
  match @env.get_env_var("SHANHAI_HOST") {
    Some(v) if v.length() > 0 => config = { ..config, host: v, }
    _ => ()
  }
  match @env.get_env_var("SHANHAI_PORT") {
    Some(v) => {
      let port = @string.parse_int(v) catch {
        _ => raise StartError("SHANHAI_PORT is not a number: " + v)
      }
      config = { ..config, port: require_port(port), }
    }
    None => ()
  }
  match @env.get_env_var("SHANHAI_MAX_CONNECTIONS") {
    Some(v) => {
      let n = @string.parse_int(v) catch {
        _ => raise StartError("SHANHAI_MAX_CONNECTIONS is not a number: " + v)
      }
      config = {
        ..config,
        max_connections: require_positive("SHANHAI_MAX_CONNECTIONS", n),
      }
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
  match @env.get_env_var("SHANHAI_SHUTDOWN_TIMEOUT_MS") {
    Some(v) => {
      let ms = @string.parse_int(v) catch {
        _ =>
          raise StartError("SHANHAI_SHUTDOWN_TIMEOUT_MS is not a number: " + v)
      }
      // Unlike the other deadlines, zero is meaningful: it disables the hard
      // deadline instead of expiring immediately. A negative value would make
      // the watchdog's polling loop nonsensical, so it is rejected.
      if ms < 0 {
        raise StartError("SHANHAI_SHUTDOWN_TIMEOUT_MS must not be negative")
      }
      config = { ..config, shutdown_timeout_ms: ms, }
    }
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
    Some(v) => {
      let ms = @string.parse_int(v) catch {
        _ => raise StartError(key + " is not a number: " + v)
      }
      apply(config, require_positive(key, ms))
    }
    None => config
  }
}

///|
/// The smallest TCP port a listener can bind.
const MIN_PORT : Int32 = 1

///|
/// The largest TCP port a listener can bind.
const MAX_PORT : Int32 = 65535

///|
/// Reject a port outside `1..=65535` before it reaches the socket layer.
fn require_port(value : Int32) -> Int32 raise StartError {
  if value < MIN_PORT || value > MAX_PORT {
    raise StartError("SHANHAI_PORT must be between 1 and 65535")
  }
  value
}

///|
/// Reject a zero or negative count or deadline; @async aborts on a semaphore of
/// size zero and expires a timer immediately on a non-positive duration.
fn require_positive(name : String, value : Int32) -> Int32 raise StartError {
  if value < 1 {
    raise StartError(name + " must be positive")
  }
  value
}
