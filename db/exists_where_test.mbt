///|
test "existence query emits one constant and keeps predicate bindings" {
  let predicates : Array[Predicate] = [
    In("members.name", [Text("O'Brien"), Text("山海")]),
    Ge("age", Integer(18L)),
    IsNull("archived"),
  ]
  let sqlite = exists_where_sql("main.members", predicates)
  let pg = exists_where_sql("public.members", predicates, style=Dollar)
  assert_eq(
    sqlite.text,
    "SELECT 1 FROM main.members WHERE members.name IN (?, ?) AND age >= ? AND archived IS NULL LIMIT 1",
  )
  assert_eq(
    pg.text,
    "SELECT 1 FROM public.members WHERE members.name IN ($1, $2) AND age >= $3 AND archived IS NULL LIMIT 1",
  )
  assert_eq(sqlite.params, [Text("O'Brien"), Text("山海"), Integer(18L)])
  assert_eq(pg.params, sqlite.params)
  let any = exists_where_sql("members", [])
  assert_eq(any.text, "SELECT 1 FROM members LIMIT 1")
  assert_true(any.params.is_empty())
}

///|
test "SQLite typed existence checks matching rows without a key or decoder" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE members (name text, age integer, archived text)")
  let members : Table[Unit] = Table::new(
    name="main.members",
    id_column="not_a_column",
    columns=["not_a_projection"],
    decode=_ => abort("existence does not decode a row"),
  )
  assert_false(members.exists_where(conn, []))
  conn.exec(
    "INSERT INTO members VALUES ('O''Brien 山海', 20, NULL), ('O''Brien 山海', 22, NULL), ('O''Brien 山海', 24, 'old'), ('Ada', 40, NULL)",
  )
  let predicates : Array[Predicate] = [
    Eq("members.name", Text("O'Brien 山海")),
    Ge("age", Integer(18L)),
    IsNull("archived"),
  ]
  assert_eq(members.count_where(conn, predicates), 2L)
  assert_true(members.exists_where(conn, predicates))
  assert_true(members.exists_where(conn, []))
  assert_false(members.exists_where(conn, [Eq("name", Text("Ben"))]))
  let invalid_predicates : Array[Predicate] = [
    IsNull("bad column"),
    In("name", []),
  ]
  for invalid in invalid_predicates {
    let rejected = try {
      ignore(members.exists_where(conn, [invalid]))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_true(members.exists_where(conn, predicates))
}

///|
test "grouped existence SQL preserves precedence and binding order" {
  let filter = Filter::all([
    Filter::pred(In("members.name", [Text("O'Brien"), Text("山海")])),
    Filter::any([
      Filter::pred(Ge("age", Integer(18L))),
      Filter::pred(IsNull("archived")).negate(),
    ]),
  ])
  let sqlite = exists_filter_sql("main.members", filter)
  let pg = exists_filter_sql("public.members", filter, style=Dollar)
  assert_eq(
    sqlite.text,
    "SELECT 1 FROM main.members WHERE (members.name IN (?, ?) AND (age >= ? OR NOT (archived IS NULL))) LIMIT 1",
  )
  assert_eq(
    pg.text,
    "SELECT 1 FROM public.members WHERE (members.name IN ($1, $2) AND (age >= $3 OR NOT (archived IS NULL))) LIMIT 1",
  )
  assert_eq(sqlite.params, [Text("O'Brien"), Text("山海"), Integer(18L)])
  assert_eq(pg.params, sqlite.params)
}

///|
test "SQLite grouped existence respects OR boundaries and SQL NULL semantics" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE roles (tenant int, role text, status text)")
  conn.exec(
    "INSERT INTO roles VALUES (7, 'owner', 'old'), (7, 'user', 'new'), (8, 'user', NULL), (9, 'user', 'old')",
  )
  let roles : Table[Unit] = Table::new(
    name="main.roles",
    id_column="not_a_column",
    columns=["not_a_projection"],
    decode=_ => abort("existence does not decode a row"),
  )
  let active = Filter::any([
    Filter::pred(Eq("role", Text("owner"))),
    Filter::pred(Eq("status", Text("old"))).negate(),
  ])
  let in_tenant = tenant => {
    Filter::all([Filter::pred(Eq("tenant", Integer(tenant))), active])
  }
  assert_eq(roles.count_filter(conn, in_tenant(7L)), 2L)
  assert_true(roles.exists_filter(conn, in_tenant(7L)))
  // NOT (NULL = 'old') remains unknown. Another tenant's active user
  // cannot satisfy this filter through the OR branch.
  assert_false(roles.exists_filter(conn, in_tenant(8L)))
  assert_false(roles.exists_filter(conn, in_tenant(9L)))
  let invalid = Filter::any([active, Filter::all([]).negate()])
  let rejected = try {
    ignore(roles.exists_filter(conn, invalid))
    false
  } catch {
    DbError::Invalid(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_true(roles.exists_filter(conn, Filter::pred(IsNull("status"))))
}
