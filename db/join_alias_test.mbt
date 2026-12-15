///|
test "join aliases bind each role once and preserve filters for the unpaged count" {
  let base = Select::new("public.staff").where_eq("staff.team", Integer(7L))
  let query = base
    .left_join_as("public.staff", "boss", "staff.boss_id", "boss.id")
    .inner_join_as("staff", "coach", "boss.coach_id", "coach.id")
    .columns(["staff.id", "boss.id", "coach.id"])
    .where_eq("coach.name", Text("O'Brien"))
    .limit(3)
  let source = "public.staff LEFT JOIN public.staff AS boss ON staff.boss_id = boss.id INNER JOIN staff AS coach ON boss.coach_id = coach.id"
  let page = query.to_sql(style=Dollar)
  let count = query.to_count_sql(style=Dollar)
  let filtered = source + " WHERE staff.team = $1 AND coach.name = $2"
  assert_eq(
    page.text,
    "SELECT staff.id, boss.id, coach.id FROM " + filtered + " LIMIT 3",
  )
  assert_eq(count.text, "SELECT COUNT(*) AS n FROM " + filtered)
  assert_eq(count.params, [Integer(7L), Text("O'Brien")])
  assert_eq(page.params, count.params)
  assert_eq(
    query.to_count_sql().text,
    "SELECT COUNT(*) AS n FROM " +
    source +
    " WHERE staff.team = ? AND coach.name = ?",
  )
  assert_eq(
    base.to_sql().text,
    "SELECT * FROM public.staff WHERE staff.team = ?",
  )
}

///|
fn reject_join_alias(query : Select) -> Unit raise {
  for count in [true, false] {
    let rejected = try {
      ignore(if count { query.to_count_sql() } else { query.to_sql() })
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "aliased joins validate table and references against visible bindings" {
  let base = Select::new("main.staff")
  let assigned = base.left_join_as("tasks", "todo", "staff.id", "todo.owner")
  for role in ["", "x.y", "2boss", "two words", "STAFF", "x".repeat(64)] {
    reject_join_alias(
      base.left_join_as("staff", role, "staff.boss_id", role + ".id"),
    )
  }
  for
    query in [
      base.inner_join_as("db.main.tasks", "work", "staff.id", "work.owner"),
      base.inner_join_as("main.", "work", "staff.id", "work.owner"),
      base.inner_join_as("tasks", "work", "id", "work.owner"),
      base.inner_join_as("tasks", "work", "staff.id", "tasks.owner"),
      base.inner_join_as("tasks", "work", "staff.id", "other.work.owner"),
      assigned.left_join("notes", "tasks.id", "notes.task"),
      assigned.inner_join("other.TODO", "staff.id", "TODO.owner"),
      assigned.left_join_as("tasks", "Todo", "staff.id", "Todo.owner"),
      assigned.left_join_as("tasks", "done", "done.id", "done.owner"),
    ] {
    reject_join_alias(query)
  }
  let longest = "x".repeat(63)
  let joined = assigned.inner_join_as(
    "notes",
    longest,
    "TODO.id",
    longest + ".task",
  )
  assert_true(joined.to_sql().text.contains(" AS " + longest + " ON TODO.id"))
  // The alias hides the physical name, so that name is available for another role.
  let second = assigned.inner_join("tasks", "todo.owner", "tasks.owner")
  assert_true(second.to_sql().text.contains(" INNER JOIN tasks ON todo.owner"))
}

///|
test "SQLite self-joins keep unmatched rows, repeated roles and all count modes" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE staff (id INTEGER PRIMARY KEY, boss_id INTEGER, team INTEGER); INSERT INTO staff VALUES (1,NULL,7),(2,1,7),(3,1,7),(4,2,7),(5,NULL,8)",
  )
  let base = Select::new("main.staff").where_eq("staff.team", Integer(7L))
  let joined = base.left_join_as(
    "main.staff", "reports", "staff.id", "reports.boss_id",
  )
  let page = joined
    .columns(["staff.id", "reports.id"])
    .order_by("staff.id", Asc)
    .order_by("reports.id", Asc)
    .limit(2)
    .offset(2)
  let rows = sqlite_join_rows(conn, page.to_sql())
  assert_eq(rows.length(), 2)
  assert_eq(rows[0].get_all("id"), [Integer(2L), Integer(4L)])
  assert_eq(rows[1].get_all("id"), [Integer(3L), Null])
  let chain = base
    .inner_join_as("staff", "boss", "staff.boss_id", "boss.id")
    .inner_join_as("staff", "chief", "boss.boss_id", "chief.id")
    .columns(["staff.id", "boss.id", "chief.id"])
  let matched = sqlite_join_rows(conn, chain.to_sql())
  assert_eq(matched.length(), 1)
  assert_eq(matched[0].get_all("id"), [Integer(4L), Integer(2L), Integer(1L)])
  let distinct = joined.columns(["staff.id"]).distinct()
  let grouped = joined
    .group_by(["staff.id"], aggregates=[("n", Count("reports.id"))])
    .having("n", AtLeast, Integer(1L))
  for
    (query, expected) in [
      (page, 5L),
      (distinct, 4L),
      (grouped, 2L),
      (chain, 1L),
    ] {
    let total = sqlite_join_rows(conn, query.to_count_sql())
    assert_eq(row_int(total[0], "n"), Some(expected))
  }
}

///|
test "aliases reject folded 63-byte collisions but ordinary joins keep long names" {
  let role = "x".repeat(63)
  let table = role + "more"
  let base = Select::new(table)
  reject_join_alias(
    base.left_join_as("items", role, table + ".id", role + ".owner"),
  )
  let joined = Select::new("staff").left_join_as(
    "items",
    role,
    "staff.id",
    role + ".owner",
  )
  reject_join_alias(joined.inner_join(table, role + ".id", table + ".owner"))
  reject_join_alias(
    base.inner_join_as("items", "todo", role + ".id", "todo.owner"),
  )
  let legacy = base.inner_join(role, table + ".id", role + ".owner")
  assert_true(legacy.to_sql().text.contains(" INNER JOIN " + role + " ON "))
}
