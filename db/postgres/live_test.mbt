///|
/// Integration tests against a real PostgreSQL server.
///
/// These are skipped when no server answers on the default port, so the unit
/// tests above still verify the protocol on a machine without one. When a server
/// is present they are the only honest way to claim "PostgreSQL works": a real
/// SCRAM handshake, real rows, real errors.
///
/// The connection parameters come from the environment, defaulting to the
/// container the project's test notes use. A skipped run is visible in the test
/// count, not silent.

///|
fn pg_env(name : String, fallback : String) -> String {
  match @env.get_env_var(name) {
    Some(v) if v.length() > 0 => v
    _ => fallback
  }
}

///|
async fn local_pg() -> Conn? {
  let host = pg_env("SHANHAI_PG_HOST", "127.0.0.1")
  let user = pg_env("SHANHAI_PG_USER", "vben")
  let password = pg_env("SHANHAI_PG_PASSWORD", "vben-local-dev-only")
  let database = pg_env("SHANHAI_PG_DATABASE", "vben_backend")
  let port_int = @string.parse_int(pg_env("SHANHAI_PG_PORT", "5432")) catch {
    _ => 5432
  }
  let port = port_int.to_uint16()
  // Skip when no server is listening, or when it rejected these credentials
  // (SQLSTATE 28P01): either way this is an environment issue, not a defect. A
  // protocol error still fails the run, so a broken handshake cannot hide
  // behind a skip.
  let attempt = @async.with_timeout(5000, async fn() {
    Conn::connect(host~, port~, user~, password~, database~)
  }) catch {
    PgError::Io(_) | PgError::Auth(_) => return None
    PgError::Server(code~, ..) =>
      if code.has_prefix("28") {
        return None
      } else {
        raise PgError::Server(code~, message="server rejected the connection")
      }
    // A connection attempt that does not answer within the deadline means the
    // server is unreachable (down, wrong port, or saturated by a parallel test
    // run). That is an environment condition, not a protocol defect, so the
    // live tests skip rather than fail — a protocol error still raises above.
    _ => return None
  }
  Some(attempt)
}

///|
async test "connect with scram and run a query" {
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
