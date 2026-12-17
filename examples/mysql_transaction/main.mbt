///|
fn required_env(name : String) -> String raise {
  let value = @env.get_env_var(name).unwrap_or("")
  guard !value.is_empty() else { raise Failure("missing " + name) }
  value
}

///|
fn example_port(name : String, fallback : String) -> Int32 raise {
  let port = @string.parse_int(@env.get_env_var(name).unwrap_or(fallback))
  guard port > 0 && port <= 65535 else { raise Failure("invalid " + name) }
  port
}

///|
fn demo_routes(pool : @mysql.Pool) -> @web.App {
  @web.App::new()
  .try_get("/ready", _ => @web.Response::text("ready"))
  .try_post(
    "/save",
    @integrations.mysql_transaction_handler(pool, (_, conn) => {
      ignore(
        conn.execute("INSERT INTO shanhai_demo_outcomes VALUES (?)", ["saved"]),
      )
      @db.TransactionDecision::Commit(@web.Response::text("saved"))
    }),
  )
  .try_post(
    "/decline",
    @integrations.mysql_transaction_handler(pool, (_, conn) => {
      ignore(
        conn.execute("INSERT INTO shanhai_demo_outcomes VALUES (?)", [
          "declined",
        ]),
      )
      @db.TransactionDecision::Rollback(@web.Response::text("declined"))
    }),
  )
}

///|
async fn run_demo() -> Unit {
  let pool = @mysql.Pool::new(
    host="127.0.0.1",
    port=example_port("SHANHAI_MYSQL_PORT", "3306"),
    user=required_env("SHANHAI_MYSQL_USER"),
    password=@env.get_env_var("SHANHAI_MYSQL_PASSWORD").unwrap_or(""),
    database=required_env("SHANHAI_MYSQL_DATABASE"),
    max_size=1,
  )
  defer pool.close()
  pool.run(conn => {
    let found = conn.query("SELECT label FROM shanhai_demo_outcomes LIMIT 1", [])
    guard found.is_empty() else { raise Failure("expected a fresh demo table") }
  })
  @server.run_with(
    demo_routes(pool),
    config=@server.Config::new(
      host="127.0.0.1",
      port=example_port("SHANHAI_PORT", "8080"),
    ),
  )
}

///|
async fn main {
  run_demo() catch {
    _ => {
      eprintln(
        "MySQL transaction demo failed; check local ports, credentials and fresh table setup.",
      )
      @env.exit(1)
    }
  }
}
