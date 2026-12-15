///|
async test "PostgreSQL aliases self-join output and counts unpaged distinct tuples including NULL" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  setup_staff_roles(conn)
  let base = @db.Select::new("pg_temp.staff")
    .left_join_as("pg_temp.staff", "boss", "staff.boss_id", "boss.id")
    .where_eq("staff.team", @db.Integer(7L))
  let role_rows = base
    .columns_as([("staff.id", "Staff_ID"), ("boss.id", "select")])
    .order_by("staff.id", @db.Asc)
    .limit(2)
  let named = pg_join_rows(conn, role_rows.to_sql(style=@db.Dollar))
  assert_eq(named.map(row => row.names()), [
    ["Staff_ID", "select"],
    ["Staff_ID", "select"],
  ])
  assert_eq(named.map(row => (row.get("Staff_ID"), row.get("select"))), [
    (Some(@db.Integer(1L)), Some(@db.Null)),
    (Some(@db.Integer(2L)), Some(@db.Integer(1L))),
  ])
  let label = "t".repeat(63)
  let query = base
    .columns_as([("staff.team", label), ("boss.id", "boss_id")])
    .distinct()
    .order_by("boss.id", @db.Asc)
    .limit(1)
    .offset(1)
  let page = pg_join_rows(conn, query.to_sql(style=@db.Dollar))
  assert_eq(page.length(), 1)
  assert_eq(page[0].names(), [label, "boss_id"])
  assert_eq(@db.row_int(page[0], label), Some(7L))
  assert_eq(@db.row_int(page[0], "boss_id"), Some(2L))
  let count = pg_join_rows(conn, query.to_count_sql(style=@db.Dollar))
  assert_eq(@db.row_int(count[0], "n"), Some(3L))
}
