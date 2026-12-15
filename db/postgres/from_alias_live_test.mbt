///|
async test "PostgreSQL binds a report using the root role and joined role" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE staff (id bigint, boss bigint, team bigint)",
    ),
  )
  ignore(
    conn.execute_params("INSERT INTO staff VALUES ($1,$1,$3), ($2,$1,$3)", [
      Int(1L),
      Int(2L),
      Int(7L),
    ]),
  )
  let report = @db.Select::from_as("pg_temp.staff", "employee")
    .inner_join_as("pg_temp.staff", "manager", "employee.boss", "manager.id")
    .columns_as([("employee.id", "employee_id"), ("manager.id", "manager_id")])
    .where_eq("employee.team", @db.Integer(7L))
    .where_eq("manager.id", @db.Integer(1L))
    .order_by_output("employee_id", @db.Desc)
    .limit(1)
  let sql = report.to_sql(style=@db.Dollar)
  assert_eq(sql.params, [@db.Integer(7L), @db.Integer(1L)])
  assert_eq(conn.query_params(sql.text, params_of(sql.params)), [
    [Some("2"), Some("1")],
  ])
  let count = report.to_count_sql(style=@db.Dollar)
  assert_eq(conn.query_params(count.text, params_of(count.params)), [
    [Some("2")],
  ])
}
