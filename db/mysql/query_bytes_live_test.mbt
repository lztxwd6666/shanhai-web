///|
test "MySQL query_bytes preserves binary bytes, empty and SQL NULL after another query" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  let sql = "SELECT UNHEX(?), UNHEX(''), NULL"
  let rows = conn.query_bytes(sql, ["00ff41"])
  assert_eq(rows, [[Some(b"\x00\xffA"), Some(b""), None]])
  let strict = try {
    ignore(conn.query(sql, ["00ff41"]))
    false
  } catch {
    MysqlError::Decode(column=0) => true
    e => raise e
  }
  assert_true(strict)
  assert_eq(conn.query("SELECT ?", ["ready"]), [[Some("ready")]])
  assert_eq(rows, [[Some(b"\x00\xffA"), Some(b""), None]])
  assert_eq(conn.query_bytes("SELECT UNHEX(?) WHERE 1 = 0", ["ff"]), [])
}
