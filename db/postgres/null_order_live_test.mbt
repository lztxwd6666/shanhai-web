///|
async test "PostgreSQL preserves native order and supports either explicit NULL position" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE tasks (id bigint, project bigint, due bigint)",
    ),
  )
  let insert = "INSERT INTO tasks VALUES ($1, $2, $3)"
  ignore(conn.execute_params(insert, [Int(1L), Int(7L), Null]))
  ignore(conn.execute_params(insert, [Int(2L), Int(7L), Int(12L)]))
  ignore(conn.execute_params(insert, [Int(3L), Int(8L), Int(1L)]))
  let filtered = @db.Select::new("tasks")
    .columns(["id"])
    .where_eq("project", @db.Integer(7L))
    .limit(1)
  for
    (query, expected) in [
      (filtered.order_by("due", @db.Asc), "2"),
      (filtered.order_by_nulls("due", @db.Asc, nulls_first=true), "1"),
      (filtered.order_by_nulls("due", @db.Desc, nulls_first=false), "2"),
    ] {
    let sql = query.to_sql(style=@db.Dollar)
    assert_eq(conn.query_params(sql.text, params_of(sql.params)), [
      [Some(expected)],
    ])
  }
}
