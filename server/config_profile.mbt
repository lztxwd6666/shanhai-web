///|
/// Overlay an explicit, nonsecret JSON listener profile on a code-owned base.
/// No file discovery, environment access, or listener I/O occurs. Up to 8192
/// UTF-16 code units; only the port, resource deadlines/cap and reuse_port are
/// configurable. Bind address, TLS, observers and all omitted settings stay
/// on the base. The object must use unique keys and decimal integer tokens.
/// Call `Config::from_env(base=...)` afterward to give deployment overrides
/// precedence. Invalid input never appears in profile diagnostics.
pub fn Config::from_json(
  text : String,
  base~ : Config,
) -> Config raise StartError {
  if text.length() > 8192 {
    raise StartError("listener profile too large")
  }
  let json = @json.parse(
    text,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    _ => raise StartError("invalid listener profile JSON or duplicate key")
  }
  guard json is @json.Object(fields) else {
    raise StartError("listener profile must be an object")
  }
  let mut cfg = base
  for key, value in fields {
    cfg = profile_field(cfg, key, value)
  }
  cfg
}

///|
fn profile_field(
  cfg : Config,
  key : String,
  value : @json.Json,
) -> Config raise StartError {
  match key {
    "port" => { ..cfg, port: profile_int(key, value, high=MAX_PORT), }
    "max_connections" => cfg.max_connections(profile_int(key, value))
    "head_timeout_ms" => cfg.head_timeout_ms(profile_int(key, value))
    "body_timeout_ms" => cfg.body_timeout_ms(profile_int(key, value))
    "idle_timeout_ms" => cfg.idle_timeout_ms(profile_int(key, value))
    "shutdown_timeout_ms" =>
      cfg.shutdown_timeout_ms(profile_int(key, value, low=0))
    "reuse_port" =>
      match value {
        @json.True => cfg.reuse_port(true)
        @json.False => cfg.reuse_port(false)
        _ => raise StartError("listener profile reuse_port must be a Boolean")
      }
    _ => raise StartError("unknown listener profile field")
  }
}

///|
fn profile_int(
  key : String,
  value : @json.Json,
  low~ : Int32 = 1,
  high~ : Int32 = 2147483647,
) -> Int32 raise StartError {
  guard value is @json.Number(_, repr=Some(raw)) else {
    raise StartError("listener profile " + key + " must be an integer")
  }
  let number = @string.parse_int(raw) catch {
    _ =>
      raise StartError(
        "listener profile " + key + " must be a 32-bit decimal integer",
      )
  }
  guard number >= low && number <= high else {
    raise StartError("listener profile " + key + " outside accepted range")
  }
  number
}
