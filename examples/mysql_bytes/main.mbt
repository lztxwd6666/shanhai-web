///|
fn demo_env(name : String, fallback : String) -> String {
  @env.get_env_var(name).unwrap_or(fallback)
}

///|
fn run_demo() -> Unit raise {
  let user = demo_env("SHANHAI_MYSQL_USER", "")
  let database = demo_env("SHANHAI_MYSQL_DATABASE", "")
  guard !user.is_empty() && !database.is_empty() else {
    raise Failure(
      "set SHANHAI_MYSQL_USER and SHANHAI_MYSQL_DATABASE for a disposable local database",
    )
  }
  let port = @string.parse_int(demo_env("SHANHAI_MYSQL_PORT", "3306"))
  let conn = @mysql.Conn::open(
    host="127.0.0.1",
    port~,
    user~,
    password=demo_env("SHANHAI_MYSQL_PASSWORD", ""),
    database~,
  )
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_blob_demo (slot INT PRIMARY KEY, payload BLOB)",
      [],
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO shanhai_blob_demo VALUES (1, UNHEX(?)), (2, UNHEX('')), (3, NULL)",
      ["00ff41"],
    ),
  )
  let rows = conn.query_bytes(
    "SELECT payload FROM shanhai_blob_demo ORDER BY slot",
    [],
  )
  guard rows is [[Some(nonempty)], [Some(empty)], [None]] else {
    raise Failure("unexpected binary, empty, or NULL results")
  }
  println("nonempty: \{@util.hex(nonempty[:])} (\{nonempty.length()} bytes)")
  println("empty: \{empty.length()} bytes")
  println("missing: SQL NULL")
}

///|
fn main {
  run_demo() catch {
    _ => {
      println(
        "MySQL byte demo failed; check the local fixture and SHANHAI_MYSQL_* settings.",
      )
      @env.exit(1)
    }
  }
}
