///|
async fn setup_staff_roles(conn : Conn) -> Unit raise PgError {
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE staff (id int PRIMARY KEY, boss_id int, team int)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO staff VALUES (1,NULL,7),(2,1,7),(3,1,7),(4,2,7),(5,NULL,8)",
    ),
  )
}

///|
async test "PostgreSQL self-joins keep unmatched rows, repeated roles and all count modes" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  setup_staff_roles(conn)
  let base = @db.Select::new("pg_temp.staff").where_eq(
    "staff.team",
    @db.Integer(7L),
  )
  let joined = base.left_join_as(
    "pg_temp.staff", "reports", "staff.id", "reports.boss_id",
  )
  let page = joined
    .columns(["staff.id", "reports.id"])
    .order_by("staff.id", @db.Asc)
    .order_by("reports.id", @db.Asc)
    .limit(2)
    .offset(2)
  let rows = pg_join_rows(conn, page.to_sql(style=@db.Dollar))
  assert_eq(rows.length(), 2)
  assert_eq(rows[0].get_all("id"), [@db.Integer(2L), @db.Integer(4L)])
  assert_eq(rows[1].get_all("id"), [@db.Integer(3L), @db.Null])
  let chain = base
    .inner_join_as("staff", "boss", "staff.boss_id", "boss.id")
    .inner_join_as("staff", "chief", "boss.boss_id", "chief.id")
    .columns(["staff.id", "boss.id", "chief.id"])
  let matched = pg_join_rows(conn, chain.to_sql(style=@db.Dollar))
  assert_eq(matched.length(), 1)
  assert_eq(matched[0].get_all("id"), [
    @db.Integer(4L),
    @db.Integer(2L),
    @db.Integer(1L),
  ])
  let distinct = joined.columns(["staff.id"]).distinct()
  let grouped = joined
    .group_by(["staff.id"], aggregates=[("n", @db.Count("reports.id"))])
    .having("n", @db.AtLeast, @db.Integer(1L))
  for
    (query, expected) in [
      (page, 5L),
      (distinct, 4L),
      (grouped, 2L),
      (chain, 1L),
    ] {
    let total = pg_join_rows(conn, query.to_count_sql(style=@db.Dollar))
    assert_eq(@db.row_int(total[0], "n"), Some(expected))
  }
}
