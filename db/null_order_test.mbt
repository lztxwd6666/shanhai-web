///|
test "SQLite bounded nullable sort can put missing values after dates" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE tasks (id INTEGER, project INTEGER, due INTEGER)")
  let insert = conn.prepare("INSERT INTO tasks VALUES (?, ?, ?)")
  defer insert.finalize()
  insert.execute([Integer(1L), Integer(7L), Null])
  insert.execute([Integer(2L), Integer(7L), Integer(12L)])
  insert.execute([Integer(3L), Integer(8L), Integer(1L)])
  let query = Select::new("tasks")
    .columns_as([("tasks.id", "task_id")])
    .where_eq("project", Integer(7L))
    .order_by_nulls("tasks.due", Asc, nulls_first=false)
    .order_by("id", Asc)
    .limit(1)
  let page = query.to_sql()
  let stmt = conn.prepare(page.text)
  defer stmt.finalize()
  assert_eq(stmt.all(page.params)[0].get("task_id"), Some(Integer(2L)))
  let count = query.to_count_sql()
  let total = conn.prepare(count.text)
  defer total.finalize()
  assert_eq(total.all(count.params)[0].get("n"), Some(Integer(2L)))
}

///|
test "nullable sort interleaves with regular sorts and does not order the count" {
  let sorted = Select::new("tasks")
    .where_eq("project", Integer(7L))
    .order_by_nulls("due", Asc, nulls_first=true)
    .order_by("project", Desc)
    .order_by_nulls("closed_at", Desc, nulls_first=false)
    .limit(2)
  let sql = sorted.to_sql(style=Dollar)
  assert_eq(
    sql.text,
    "SELECT * FROM tasks WHERE project = $1 ORDER BY due ASC NULLS FIRST, " +
    "project DESC, closed_at DESC NULLS LAST LIMIT 2",
  )
  assert_eq(sql.params, [Integer(7L)])
  assert_eq(
    sorted.to_count_sql().text,
    "SELECT COUNT(*) AS n FROM tasks WHERE project = ?",
  )
}
