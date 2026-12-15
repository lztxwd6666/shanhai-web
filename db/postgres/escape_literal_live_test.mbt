///|
async test "simple PostgreSQL query accepts a documented escape literal and its continuation" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  assert_eq(conn.query("SELECT E'it\\'s; fine' AS note"), [[Some("it's; fine")]])
  assert_eq(
    conn.query("SELECT e'first ' -- next line\n 'it\\'s; next' AS note"),
    [[Some("first it's; next")]],
  )
  assert_eq(conn.query("SELECT 'trailing backslash\\' AS note"), [
    [Some("trailing backslash\\")],
  ])
  assert_eq(conn.query("SELECT 7; -- note"), [[Some("7")]])
}
