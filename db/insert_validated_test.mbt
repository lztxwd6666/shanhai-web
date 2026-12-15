///|
fn validate_user_input(row : @db.Row) -> Array[@validation.Violation] {
  let name_error = match row.get("name") {
    Some(@db.Text(name)) => @validation.string_length(["name"], name, min=2)
    value => @validation.required(["name"], value)
  }
  let age_error = match row.get("age") {
    Some(@db.Integer(age)) => @validation.int_range(["age"], age, min=0L)
    _ => None
  }
  [name_error, age_error].filter_map(error => error)
}

///|
test "insert_validated returns structured failures in rule order without writing" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)",
  )
  let users = user_table()
  let result = users.insert_validated(
    conn,
    [("age", @db.Integer(-1L)), ("name", @db.Text("🌊"))],
    validate=validate_user_input,
  )
  guard result is Err(errors) else { fail("expected rejection") }
  assert_eq(errors, [
    @validation.string_length(["name"], "🌊", min=2).unwrap(),
    @validation.int_range(["age"], -1L, min=0L).unwrap(),
  ])
  assert_eq(users.count(conn), 0L)
  conn.close()
  // Missing data reaches the validator even on the DEFAULT VALUES path.
  let missing = users.insert_validated(conn, [], validate=validate_user_input)
  guard missing is Err(errors) else { fail("expected missing name") }
  assert_eq(errors[0].code, "missing")
  let present = users.insert_validated(
    conn,
    [("name", @db.Null), ("age", @db.Integer(-1L))],
    validate=validate_user_input,
  )
  guard present is Err(errors) else { fail("expected invalid age") }
  assert_eq(errors.map(e => e.code), ["range"])
}

///|
test "insert_validated checks assignment and projection shape before calling validation" {
  let conn = @db.Conn::memory()
  conn.close()
  let users = user_table()
  let empty = @db.Table::new(
    name="users",
    id_column="id",
    columns=[],
    decode=decode_user,
  )
  let mut calls = 0
  for
    (table, values) in [
      (users, [("undeclared", @db.Null)]),
      (users, [("name", @db.Text("A")), ("name", @db.Text("B"))]),
      (empty, []),
    ] {
    let invalid = try {
      ignore(
        table.insert_validated(conn, values, validate=_ => {
          calls = calls + 1
          []
        }),
      )
      false
    } catch {
      @db.DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
  assert_eq(calls, 0)
}

///|
test "insert_validated writes only the checked snapshot and returns generated defaults" {
  let conn = @db.Conn::memory()
  defer conn.close()
  if !sqlite_supports_returning(conn) {
    return
  }
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT DEFAULT 'server', age INTEGER DEFAULT 18)",
  )
  let users = user_table()
  let values = [("name", @db.Text("O'Brien"))]
  let result = users.insert_validated(conn, values, validate=row => {
    let errors = validate_user_input(row)
    values[0] = ("name", @db.Text("replacement"))
    row.values[0] = @db.Text("edited")
    users.columns.clear()
    errors
  })
  guard result is Ok(user) else { fail("unexpected rejection") }
  assert_eq(user.name, "O'Brien")
  assert_eq(user.age, 18L)
  let stored = users.find(conn, @db.Integer(user.id))
  guard stored is Some(saved) else { fail("missing row") }
  assert_eq(saved.name, "O'Brien")
  let defaulted = user_table().insert_validated(conn, [], validate=_ => [])
  guard defaulted is Ok(user) else { fail("expected default row") }
  assert_eq(user.name, "server")
}
