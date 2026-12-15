///|
/// Never fall back to a shared or empty token, even on loopback.
fn configured_token() -> String raise {
  let token = @env.get_env_var("TASKS_TOKEN").unwrap_or("")
  if token.length() != 64 || !token.iter().all(c => c.is_ascii_hexdigit()) {
    raise Failure("TASKS_TOKEN must be 64 hexadecimal characters")
  }
  token
}

///|
async fn serve() -> Unit {
  let token = configured_token()
  let config = @server.Config::from_env(base=@server.Config::new()) catch {
    error => raise Failure(error.to_string())
  }
  let path = @env.get_env_var("TASKS_DB").unwrap_or("tasks.sqlite3")
  if path.trim().is_empty() {
    raise Failure("TASKS_DB cannot be empty")
  }
  // SQLite is synchronous. Keep lock waits short on the shared event loop.
  let conn = @db.Conn::open(path~, busy_ms=100) catch {
    error => raise Failure(error.to_string())
  }
  defer conn.close()
  let app = routes(conn, token)
  // run_with checks all deferred registrations before binding. On SIGTERM
  // the runtime cancels the listener and Shanhai drains accepted requests.
  @server.run_with(app, config~) catch {
    error => raise Failure(error.to_string())
  }
}

///|
async fn main {
  serve() catch {
    error => {
      eprintln("tasks: " + error.to_string())
      @env.exit(1)
    }
  }
}
