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
