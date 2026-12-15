///|
async test "PostgreSQL typed writes reject undeclared columns before SQL" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE members (id serial PRIMARY KEY, name text, note text)",
    ),
  )
  let users = PgTable::new(
    name="pg_temp.members",
    id_column="id",
    columns=["id", "name"],
    decode=decode_pg_user,
  )
  let id = @db.Integer(users.insert(conn, [("name", @db.Text("Ada"))]))
  // Mutating the exposed projection must not grant write access.
  users.columns.push("note")
  for name in ["note", "NAME", "members.name", "absent"] {
    let values = [(name, @db.Text("Ben"))]
    for op in 0..<4 {
      let rejected = try {
        match op {
          0 => ignore(users.insert(conn, values))
          1 => ignore(users.insert_get(conn, values))
          2 => ignore(users.update(conn, id, values))
          _ => ignore(users.update_where(conn, values, [@db.IsNull("note")]))
        }
        false
      } catch {
        PgError::Invalid(_) => true
        _ => false
      }
      assert_true(rejected, msg=name + " op=" + op.to_string())
    }
  }
  ignore(users.columns.pop())
  // id_column enables lookups. It is not an implicit assignment grant.
  for columns in [[], ["name"]] {
    let projection = PgTable::new(
      name=users.name,
      id_column="id",
      columns~,
      decode=users.decode,
    )
    let rejected = try {
      ignore(projection.insert(conn, [("id", @db.Integer(7L))]))
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(users.count(conn), 1L)
  assert_eq(
    users.update_where(conn, [("name", @db.Text("Ben"))], [@db.IsNull("note")]),
    1,
  )
  assert_eq(users.find(conn, id).map(user => user.name), Some("Ben"))
}
