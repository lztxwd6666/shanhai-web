///|
async test "PgTable validated insert returns violations or the exact bound row" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE profiles (id text PRIMARY KEY DEFAULT 'key', name text)",
    ),
  )
  let profiles = PgTable::new(
    name="profiles",
    id_column="id",
    columns=["id", "name"],
    decode=row => @db.row_text(row, "name"),
  )
  let rejected = profiles.insert_validated(conn, [], validate=row => {
    [@validation.required(["name"], row.get("name"))].filter_map(e => e)
  })
  guard rejected is Err(errors) else { fail("expected missing name") }
  assert_eq(errors[0].code, "missing")
  assert_eq(errors[0].path, ["name"])
  assert_eq(profiles.count(conn), 0L)
  let values = [("name", @db.Text("O'Brien"))]
  let accepted = profiles.insert_validated(conn, values, validate=row => {
    let name = @db.row_text(row, "name").unwrap()
    values[0] = ("name", @db.Text("replacement"))
    row.values[0] = @db.Text("edited")
    [@validation.one_of(["name"], name, ["O'Brien"])].filter_map(e => e)
  })
  assert_eq(accepted, Ok("O'Brien"))
  assert_eq(profiles.find(conn, @db.Text("key")), Some("O'Brien"))
}

///|
async test "PgTable resolves invalid shapes and validation failures without I/O" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let profiles = PgTable::new(
    name="profiles",
    id_column="id",
    columns=["id", "name"],
    decode=row => @db.row_text(row, "name"),
  )
  let mut calls = 0
  for
    values in [
      [("other", @db.Null)],
      [("name", @db.Text("a")), ("name", @db.Text("b"))],
    ] {
    let invalid = try {
      ignore(
        profiles.insert_validated(conn, values, validate=_ => {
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
  let rejected = profiles.insert_validated(conn, [], validate=row => {
    [@validation.required(["name"], row.get("name"))].filter_map(e => e)
  })
  assert_true(rejected is Err(_))
}
