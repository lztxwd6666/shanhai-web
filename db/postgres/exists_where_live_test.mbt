///|
async test "PostgreSQL typed existence checks matching rows without a key or decoder" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE members (name text, age int, archived text)",
    ),
  )
  let members : PgTable[Unit] = PgTable::new(
    name="pg_temp.members",
    id_column="not_a_column",
    columns=["not_a_projection"],
    decode=_ => abort("existence does not decode a row"),
  )
  assert_false(members.exists_where(conn, []))
  ignore(
    conn.execute(
      "INSERT INTO members VALUES ('O''Brien 山海', 20, NULL), ('O''Brien 山海', 22, NULL), ('O''Brien 山海', 24, 'old'), ('Ada', 40, NULL)",
    ),
  )
  let predicates = [
    @db.Eq("members.name", @db.Text("O'Brien 山海")),
    @db.Ge("age", @db.Integer(18L)),
    @db.IsNull("archived"),
  ]
  assert_eq(members.count_where(conn, predicates), 2L)
  assert_true(members.exists_where(conn, predicates))
  assert_true(members.exists_where(conn, []))
  assert_false(members.exists_where(conn, [@db.Eq("name", @db.Text("Ben"))]))
  for invalid in [@db.IsNull("bad column"), @db.In("name", [])] {
    let rejected = try {
      ignore(members.exists_where(conn, [invalid]))
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_true(members.exists_where(conn, predicates))
}

///|
async test "PostgreSQL grouped existence respects OR boundaries and SQL NULL semantics" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMP TABLE roles (tenant int, role text, status text)"),
  )
  ignore(
    conn.execute(
      "INSERT INTO roles VALUES (7, 'owner', 'old'), (7, 'user', 'new'), (8, 'user', NULL), (9, 'user', 'old')",
    ),
  )
  let roles : PgTable[Unit] = PgTable::new(
    name="pg_temp.roles",
    id_column="not_a_column",
    columns=["not_a_projection"],
    decode=_ => abort("existence does not decode a row"),
  )
  let active = @db.Filter::any([
    @db.Filter::pred(@db.Eq("role", @db.Text("owner"))),
    @db.Filter::pred(@db.Eq("status", @db.Text("old"))).negate(),
  ])
  let in_tenant = tenant => {
    @db.Filter::all([
      @db.Filter::pred(@db.Eq("tenant", @db.Integer(tenant))),
      active,
    ])
  }
  assert_eq(roles.count_filter(conn, in_tenant(7L)), 2L)
  assert_true(roles.exists_filter(conn, in_tenant(7L)))
  // NOT (NULL = 'old') remains unknown. Another tenant's active user
  // cannot satisfy this filter through the OR branch.
  assert_false(roles.exists_filter(conn, in_tenant(8L)))
  assert_false(roles.exists_filter(conn, in_tenant(9L)))
  let invalid = @db.Filter::any([active, @db.Filter::all([]).negate()])
  let rejected = try {
    ignore(roles.exists_filter(conn, invalid))
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_true(roles.exists_filter(conn, @db.Filter::pred(@db.IsNull("status"))))
}
