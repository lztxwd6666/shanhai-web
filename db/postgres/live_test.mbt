///|
/// With no explicit endpoint, an absent local development server is optional.
/// Once configured, the live suite must actually connect: a skip should
/// never turn a missing CI service into a passing integration test.
fn pg_configured() -> Bool {
  for key in ["HOST", "PORT", "USER", "PASSWORD", "DATABASE"] {
    if @env.get_env_var("SHANHAI_PG_" + key) is Some(v) && !v.is_empty() {
      return true
    }
  }
  false
}

///|
fn pg_env(name : String, fallback : String) -> String {
  match @env.get_env_var(name) {
    Some(v) if v.length() > 0 => v
    _ => fallback
  }
}

///|
fn pg_port() -> UInt16 raise {
  let port = @string.parse_int(pg_env("SHANHAI_PG_PORT", "5432")) catch {
    _ => fail("invalid SHANHAI_PG_PORT")
  }
  guard port > 0 && port <= 65535 else { fail("invalid SHANHAI_PG_PORT") }
  port.to_uint16()
}

///|
async fn pg_connect(mode : SslMode) -> Conn {
  Conn::connect(
    host=pg_env("SHANHAI_PG_HOST", "127.0.0.1"),
    port=pg_port(),
    user=pg_env("SHANHAI_PG_USER", "vben"),
    password=pg_env("SHANHAI_PG_PASSWORD", ""),
    database=pg_env("SHANHAI_PG_DATABASE", "vben_backend"),
    ssl_mode=mode,
  )
}

///|
fn optional_pg_error(error : PgError) -> Bool {
  if pg_configured() {
    return false
  }
  match error {
    PgError::Io(_) | PgError::Auth(_) => true
    PgError::Server(code~, ..) => code.has_prefix("28")
    _ => false
  }
}

///|
async fn local_pg(ssl_mode~ : SslMode = Prefer) -> Conn? {
  Some(pg_connect(ssl_mode)) catch {
    PgError::_ as e if optional_pg_error(e) => None
    e => raise e
  }
}

///|
async test "connect to the configured PostgreSQL server and run a query" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let rows = conn.query("SELECT 1 AS n, 'hello' AS s") catch {
    _ => fail("query")
  }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0][0], Some("1"))
  assert_eq(rows[0][1], Some("hello"))
}

///|
async test "a NULL round trips as None" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let rows = conn.query("SELECT NULL::text") catch { _ => fail("query") }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0][0], None)
}

///|
async test "ddl, insert, select, and a server error" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMPORARY TABLE shanhai_probe (id int, body text)") catch {
      _ => fail("create")
    },
  )
  let inserted = conn.execute(
    "INSERT INTO shanhai_probe VALUES (1, 'one'), (2, 'two')",
  ) catch {
    _ => fail("insert")
  }
  assert_eq(inserted, 2)
  let rows = conn.query("SELECT body FROM shanhai_probe ORDER BY id") catch {
    _ => fail("select")
  }
  assert_eq(rows.length(), 2)
  assert_eq(rows[0][0], Some("one"))
  assert_eq(rows[1][0], Some("two"))
  // A real SQLSTATE must come back, not a generic failure.
  let code = try {
    ignore(conn.query("SELECT * FROM no_such_table_here"))
    ""
  } catch {
    Server(code~, ..) => code
    _ => "unexpected"
  }
  assert_eq(code, "42P01")
}
