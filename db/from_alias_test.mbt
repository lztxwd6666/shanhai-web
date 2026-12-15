///|
test "SQLite root role is reusable across source, joined projection and total" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE staff (id INTEGER PRIMARY KEY, boss INTEGER, team INTEGER)",
  )
  let seed = conn.prepare("INSERT INTO staff VALUES (?, ?, ?)")
  defer seed.finalize()
  for (id, boss, team) in [(1L, 1L, 7L), (2L, 1L, 7L), (3L, 1L, 8L)] {
    seed.execute([Integer(id), Integer(boss), Integer(team)])
  }
  let query = Select::from_as("main.staff", "employee")
    .inner_join_as("main.staff", "manager", "employee.boss", "manager.id")
    .columns_as([("employee.id", "employee_id"), ("manager.id", "manager_id")])
    .where_eq("employee.team", Integer(7L))
    .order_by_output("employee_id", Asc)
    .limit(1)
  let sql = query.to_sql()
  let page = conn.prepare(sql.text)
  defer page.finalize()
  assert_eq(page.all(sql.params)[0].values(), [Integer(1L), Integer(1L)])
  let total = query.to_count_sql()
  let count = conn.prepare(total.text)
  defer count.finalize()
  assert_eq(count.all(total.params)[0].get("n"), Some(Integer(2L)))
}

///|
test "root alias governs joins and bind order without changing table-only SQL" {
  let plain = Select::new("staff").where_eq("id", Integer(7L))
  assert_eq(
    plain.to_sql(style=Dollar).text,
    "SELECT * FROM staff WHERE id = $1",
  )
  let source = Select::from_as("staff", "employee")
    .where_eq("employee.id", Integer(7L))
    .where_eq("employee.team", Integer(3L))
  let sql = source.to_sql(style=Dollar)
  assert_eq(
    sql.text,
    "SELECT * FROM staff AS employee WHERE employee.id = $1 AND employee.team = $2",
  )
  assert_eq(sql.params, [Integer(7L), Integer(3L)])
  for
    rejected in [
      Select::from_as("staff", "employee.role"),
      Select::from_as("staff", "a".repeat(64)),
      source.inner_join_as("staff", "EMPLOYEE", "employee.boss", "EMPLOYEE.id"),
      source.inner_join_as("staff", "manager", "staff.boss", "manager.id"),
    ] {
    let invalid = try {
      ignore(rejected.to_sql())
      false
    } catch {
      DbError::Invalid(_) => true
      e => raise e
    }
    assert_true(invalid)
  }
}
