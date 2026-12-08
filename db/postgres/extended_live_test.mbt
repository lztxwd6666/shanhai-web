///|
/// Extended-query integration tests against a real PostgreSQL server.
///
/// These prove the parameter-safe path end to end: the server parses the
/// statement, binds values separately, and reports the same rows a caller would
/// get from the simple protocol.

///|
async test "extended query binds parameters instead of interpolating" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let rows = conn.query_params("SELECT $1::int + 1 AS n", [Int(41L)]) catch {
    _ => fail("query_params")
  }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0][0], Some("42"))
}

///|
async test "a parameter carrying SQL cannot break out" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMPORARY TABLE shanhai_param_probe (body text)") catch {
      _ => fail("create")
    },
  )
  let payload = "x'; DROP TABLE shanhai_param_probe; --"
  let affected = conn.execute_params(
    "INSERT INTO shanhai_param_probe VALUES ($1)",
    [Text(payload)],
  ) catch {
    _ => fail("insert")
  }
  assert_eq(affected, 1)
  let rows = conn.query_params("SELECT body FROM shanhai_param_probe", []) catch {
    _ => fail("select")
  }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0][0], Some(payload))
}

///|
async test "a NULL parameter is SQL NULL" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let rows = conn.query_params("SELECT $1::text IS NULL AS yes", [Null]) catch {
    _ => fail("query")
  }
  assert_eq(rows[0][0], Some("t"))
}

///|
async test "query_rows maps names and common types" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let rows = conn.query_rows("SELECT 7::int AS n, 'x'::text AS s, true AS b", []) catch {
    _ => fail("rows")
  }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get("n"), Some(@db.Integer(7L)))
  assert_eq(rows[0].get("s"), Some(@db.Text("x")))
  assert_eq(rows[0].get("b"), Some(@db.Integer(1L)))
  assert_eq(rows[0].name(2), "b")
}
