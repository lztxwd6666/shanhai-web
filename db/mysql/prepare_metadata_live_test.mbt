///|
test "MariaDB server counts actual parameter markers without executing the statement" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_prepare_meta (id INT PRIMARY KEY)",
      [],
    ),
  )
  assert_eq(conn.prepare_parameter_count("SELECT 1"), 0)
  assert_eq(conn.prepare_parameter_count("SELECT ?, '?', ?"), 2)
  assert_eq(
    conn.prepare_parameter_count("INSERT INTO shanhai_prepare_meta VALUES (?)"),
    1,
  )
  assert_eq(conn.query("SELECT COUNT(*) FROM shanhai_prepare_meta", []), [
    [Some("0")],
  ])
  assert_eq(conn.query("SHOW SESSION STATUS LIKE 'Com_stmt_close'", []), [
    [Some("Com_stmt_close"), Some("3")],
  ])
  conn.close()
  let rejected = try {
    ignore(conn.prepare_parameter_count("SELECT ?"))
    false
  } catch {
    MysqlError::Query("connection is closed") => true
    e => raise e
  }
  assert_true(rejected)
}
