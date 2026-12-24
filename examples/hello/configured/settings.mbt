///|
/// The application, not the framework, chooses the file and precedence.
async fn hello_listener_config() -> @server.Config {
  let defaults = @server.Config::new()
  let base = match @env.args() {
    [_] => defaults
    [_, "--config", path] =>
      @server.Config::from_json_file(path, base=defaults) catch {
        error => raise Failure(error.to_string())
      }
    _ => raise Failure("usage: configured [--config PATH]")
  }
  @server.Config::from_env(base~) catch {
    _ => raise Failure("invalid SHANHAI listener environment override")
  }
}
