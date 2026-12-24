///|
struct StartupSettings {
  token : String
  config : @server.Config
  path : String
}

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
/// Environment settings override the selected file for both preflight and serving.
fn startup_settings(
  base~ : @server.Config = @server.Config::new(),
) -> StartupSettings raise {
  let token = configured_token()
  let config = try {
    let effective = @server.Config::from_env(base~)
    effective.check_tcp_listener()
    effective
  } catch {
    error => raise Failure(error.to_string())
  }
  let path = @env.get_env_var("TASKS_DB").unwrap_or("tasks.sqlite3")
  if path.trim().is_empty() {
    raise Failure("TASKS_DB cannot be empty")
  }
  { token, config, path, }
}

///|
async fn serve(settings : StartupSettings) -> Unit {
  // SQLite is synchronous. Keep lock waits short on the shared event loop.
  let conn = @db.Conn::open(path=settings.path, busy_ms=100) catch {
    error => raise Failure(error.to_string())
  }
  defer conn.close()
  let app = routes(conn, settings.token)
  // run_with checks all deferred registrations before binding. On SIGTERM
  // the runtime cancels the listener and Shanhai drains accepted requests.
  @server.run_with(app, config=settings.config) catch {
    error => raise Failure(error.to_string())
  }
}

///|
/// Exercise the same SQLite adapter as startup without using its configuration.
fn check_sqlite() -> Unit raise @db.DbError {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec("SELECT 1")
}

///|
/// Check a deliberately selected existing database without opening a writer.
fn check_existing_db() -> Unit raise {
  guard @env.get_env_var("TASKS_DB") is Some(path) && !path.trim().is_empty() else {
    raise Failure("set TASKS_DB to an existing database for the read check")
  }
  let conn = @db.Conn::open_read_only(path~, busy_ms=100) catch {
    _ => raise Failure("cannot open existing Tasks database read-only")
  }
  defer conn.close()
  check_tasks_table(conn) catch {
    _ => raise Failure("existing Tasks table is not readable")
  }
}

///|
async fn start_or_check(profile : String?, check~ : Bool) -> Unit {
  let base = match profile {
    None => @server.Config::new()
    Some(path) =>
      @server.Config::from_json_file(path, base=@server.Config::new()) catch {
        error => raise Failure(error.to_string())
      }
  }
  let settings = startup_settings(base~)
  if !check {
    serve(settings)
  } else if profile is Some(_) {
    println("tasks: listener profile and environment configuration accepted")
  } else {
    println("tasks: environment configuration accepted")
  }
}

///|
async fn run_command() -> Unit {
  match @env.args() {
    [_] => start_or_check(None, check=false)
    [_, "--config", path] => start_or_check(Some(path), check=false)
    [_, "--check-config"] => start_or_check(None, check=true)
    [_, "--check-config", "--config", path] =>
      start_or_check(Some(path), check=true)
    [_, "--check-sqlite"] => {
      check_sqlite() catch {
        @db.DbError::Unavailable =>
          raise Failure(
            "SQLite runtime unavailable; verify libsqlite3 on this host",
          )
        error =>
          raise Failure("SQLite in-memory check failed: " + error.to_string())
      }
      println("tasks: SQLite in-memory check passed")
    }
    [_, "--check-existing-db"] => {
      check_existing_db()
      println("tasks: existing database read check passed")
    }
    _ =>
      raise Failure(
        "usage: tasks [--config PATH] | --check-config [--config PATH] | --check-sqlite | --check-existing-db",
      )
  }
}

///|
async fn main {
  run_command() catch {
    error => {
      eprintln("tasks: " + error.to_string())
      @env.exit(1)
    }
  }
}
