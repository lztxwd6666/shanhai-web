///|
async fn pg_join_rows(
  conn : Conn,
  sql : @db.Sql,
) -> Array[@db.Row] raise PgError {
  conn.query_rows(sql.text, params_of(sql.params))
}

///|
async test "PostgreSQL preserves duplicate labels and counts joined, distinct and grouped results" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(conn.execute("CREATE TEMPORARY TABLE members (id int, tenant int)"))
  ignore(conn.execute("CREATE TEMPORARY TABLE tickets (id int, owner_id int)"))
  ignore(conn.execute("INSERT INTO members VALUES (1,7), (2,7), (3,8)"))
  ignore(conn.execute("INSERT INTO tickets VALUES (11,1), (12,1), (13,3)"))
  let base = @db.Select::new("pg_temp.members").where_eq(
    "members.tenant",
    @db.Integer(7L),
  )
  let joined = base.left_join(
    "pg_temp.tickets", "members.id", "tickets.owner_id",
  )
  let page = joined
    .columns(["members.id", "tickets.id"])
    .order_by("members.id", @db.Asc)
    .order_by("tickets.id", @db.Asc)
    .limit(2)
    .offset(1)
  let rows = pg_join_rows(conn, page.to_sql(style=@db.Dollar))
  assert_eq(rows.length(), 2)
  assert_eq(rows[0].get_all("id"), [@db.Integer(1L), @db.Integer(12L)])
  assert_eq(rows[1].get_all("id"), [@db.Integer(2L), @db.Null])
  let inner = base
    .inner_join("tickets", "members.id", "tickets.owner_id")
    .where_gt("tickets.id", @db.Integer(11L))
  let distinct = joined
    .columns(["members.id"])
    .where_not_null("tickets.id")
    .distinct()
  let grouped = joined
    .group_by(["members.id"], aggregates=[("n", @db.Count("tickets.id"))])
    .order_by("members.id", @db.Asc)
  let groups = pg_join_rows(conn, grouped.to_sql(style=@db.Dollar))
  assert_eq(groups.map(row => @db.row_int(row, "n")), [Some(2L), Some(0L)])
  for
    (query, expected) in [
      (page, 3L),
      (inner, 1L),
      (distinct, 1L),
      (grouped, 2L),
    ] {
    let count = pg_join_rows(conn, query.to_count_sql(style=@db.Dollar))
    assert_eq(@db.row_int(count[0], "n"), Some(expected))
  }
}
