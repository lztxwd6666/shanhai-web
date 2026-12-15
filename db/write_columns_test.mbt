///|
test "write targets are bare, distinct columns even on a qualified table" {
  for style in [@db.Question, @db.Dollar] {
    for name in ["users.name", "name", "NAME"] {
      let insert_rejected = try {
        ignore(
          Insert::new("main.users")
          .set(["name", name], [Text("Ada"), Text("Ben")])
          .to_sql(style~),
        )
        false
      } catch {
        DbError::Invalid(_) => true
        _ => false
      }
      assert_true(insert_rejected, msg=name)
      let update_rejected = try {
        ignore(
          Update::new("main.users")
          .set("name", Text("Ada"))
          .set(name, Text("Ben"))
          .to_sql(style~),
        )
        false
      } catch {
        DbError::Invalid(_) => true
        _ => false
      }
      assert_true(update_rejected, msg=name)
    }
  }
  assert_eq(
    Update::new("main.users")
    .set("name", Text("Ada"))
    .where_eq("users.id", Integer(1L))
    .to_sql().text,
    "UPDATE main.users SET name = ? WHERE users.id = ?",
  )
}

///|
test "SQLite typed writes reject undeclared columns before SQL" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, note TEXT); INSERT INTO users VALUES (1, 'Ada', NULL)",
  )
  let users = Table::new(
    name="main.users",
    id_column="id",
    columns=["id", "name"],
    decode=row => row_text(row, "name"),
  )
  // Mutating the exposed projection must not grant write access.
  users.columns.push("note")
  for name in ["note", "NAME", "users.name", "absent"] {
    let values = [(name, @db.Text("Ben"))]
    for op in 0..<4 {
      let rejected = try {
        match op {
          0 => ignore(users.insert(conn, values))
          1 => ignore(users.insert_get(conn, values))
          2 => ignore(users.update(conn, Integer(1L), values))
          _ => ignore(users.update_where(conn, values, [IsNull("note")]))
        }
        false
      } catch {
        DbError::Invalid(_) => true
        _ => false
      }
      assert_true(rejected, msg=name + " op=" + op.to_string())
    }
  }
  ignore(users.columns.pop())
  // id_column enables lookups. It is not an implicit assignment grant.
  for columns in [[], ["name"]] {
    let projection = Table::new(
      name=users.name,
      id_column="id",
      columns~,
      decode=users.decode,
    )
    let rejected = try {
      ignore(projection.insert(conn, [("id", @db.Integer(7L))]))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(users.count(conn), 1L)
  assert_eq(
    users.update_where(conn, [("name", Text("Ben"))], [IsNull("note")]),
    1L,
  )
  assert_eq(users.find(conn, Integer(1L)), Some("Ben"))
}
