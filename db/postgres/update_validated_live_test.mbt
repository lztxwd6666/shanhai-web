///|
fn validation_profiles() -> PgTable[String] raise PgError {
  PgTable::new(name="profiles", id_column="id", columns=["id", "name", "age"], decode=row => {
    @db.row_text(row, "name")
  })
}

///|
async test "validated update exposes only SET fields, distinguishing NULL and omission without I/O" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let profiles = validation_profiles()
  let mut seen : @db.Row? = None
  let rejected = profiles.update_where_validated(
    conn,
    [("age", @db.Null)],
    [@db.Eq("id", @db.Integer(1L))],
    validate=row => {
      seen = Some(row)
      [
        @validation.required(["age"], row.get("age")),
        @validation.required(["name"], row.get("name")),
      ].filter_map(e => e)
    },
  )
  guard rejected is Err(errors) else { fail("expected missing name") }
  assert_eq(errors.map(e => (e.path, e.code)), [(["name"], "missing")])
  guard seen is Some(row) else { fail("expected callback") }
  assert_eq(row.names(), ["age"])
  assert_eq(row.values(), [@db.Null])
  assert_eq(row.get("name"), None)
  assert_eq(row.get("id"), None)
}

///|
async test "validated update rejects malformed guards and SET before calling validation" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let profiles = validation_profiles()
  let changes = [("name", @db.Text("Ada"))]
  let guard_id = [@db.Eq("id", @db.Integer(1L))]
  let mut calls = 0
  for
    (values, predicates) in [
      (changes, []),
      (changes, [@db.In("id", [])]),
      (changes, [@db.IsNull("bad column")]),
      ([], guard_id),
      ([("other", @db.Null)], guard_id),
      ([changes[0], changes[0]], guard_id),
    ] {
    let invalid = try {
      ignore(
        profiles.update_where_validated(conn, values, predicates, validate=_ => {
          calls = calls + 1
          []
        }),
      )
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
  assert_eq(calls, 0)
}

///|
async test "validated update binds the SET and IN snapshot and returns zero for stale writes" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE profiles (id int PRIMARY KEY, name text, age int)",
    ),
  )
  ignore(conn.execute("INSERT INTO profiles VALUES (1, 'A', 5), (2, 'B', 5)"))
  let profiles = validation_profiles()
  let ids = [@db.Integer(1L)]
  let values = [("name", @db.Text("O'Brien")), ("age", @db.Integer(6L))]
  let predicates = [@db.In("id", ids), @db.Eq("age", @db.Integer(5L))]
  let denied = profiles.update_where_validated(conn, values, predicates, validate=row => {
    let age = @db.row_int(row, "age").unwrap()
    [@validation.int_range(["age"], age, max=5L)].filter_map(e => e)
  })
  assert_true(denied is Err(_))
  assert_eq(profiles.list(conn), ["A", "B"])
  let accepted = profiles.update_where_validated(conn, values, predicates, validate=row => {
    values[0] = ("name", @db.Text("replacement"))
    ids[0] = @db.Integer(2L)
    row.values[0] = @db.Text("edited")
    []
  })
  assert_eq(accepted, Ok(1))
  assert_eq(profiles.list(conn), ["O'Brien", "B"])
  let stale = profiles.update_where_validated(
    conn,
    values,
    [@db.Eq("id", @db.Integer(1L)), @db.Eq("age", @db.Integer(5L))],
    validate=_ => [],
  )
  assert_eq(stale, Ok(0))
  assert_eq(profiles.list(conn), ["O'Brien", "B"])
}
