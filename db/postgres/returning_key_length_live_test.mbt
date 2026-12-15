///|
fn returning_key_items(key : String) -> PgTable[String] raise PgError {
  PgTable::new(name="key_items", id_column=key, columns=["name"], decode=row => {
    @db.row_text(row, "name")
  })
}

///|
async test "PostgreSQL keyed RETURNING guards cannot truncate while ordinary reads still do" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let exact = "k".repeat(63)
  let long = exact + "x"
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE key_items (" +
      exact +
      " int PRIMARY KEY, name text)",
    ),
  )
  ignore(
    conn.execute_params("INSERT INTO key_items VALUES ($1,$2)", [
      Int(7L),
      Text("original"),
    ]),
  )
  let valid = returning_key_items(exact)
  let truncated = returning_key_items(long)
  let key = @db.Integer(7L)
  for delete in [false, true] {
    let rejected = try {
      ignore(
        if delete {
          truncated.delete_get(conn, key)
        } else {
          truncated.update_get(conn, key, [("name", @db.Text("changed"))])
        },
      )
      false
    } catch {
      PgError::Invalid(message) => message.contains("63 bytes")
      e => raise e
    }
    assert_eq(truncated.find(conn, key), Some("original"))
    assert_true(rejected)
  }
  assert_eq(
    valid.update_get(conn, key, [("name", @db.Text("accepted"))]),
    Some("accepted"),
  )
  assert_eq(valid.delete_get(conn, key), Some("accepted"))
  assert_eq(valid.count(conn), 0L)
}

///|
async test "PostgreSQL regular keyed writes reject a descriptor key that would be truncated" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let exact = "k".repeat(63)
  let overlong = exact + "x"
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE key_items (" +
      exact +
      " bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, name text NOT NULL)",
    ),
  )
  let active = returning_key_items(exact)
  let stale = returning_key_items(overlong)
  let key = @db.Integer(active.insert(conn, [("name", @db.Text("original"))]))
  let outcomes = []
  for op in ["insert", "update", "delete"] {
    let result = try {
      match op {
        "insert" =>
          "returned id " +
          stale.insert(conn, [("name", @db.Text("created"))]).to_string()
        "update" =>
          "updated " +
          stale.update(conn, key, [("name", @db.Text("renamed"))]).to_string()
        "delete" => "deleted " + stale.delete(conn, key).to_string()
        _ => abort("unexpected typed write")
      }
    } catch {
      PgError::Invalid(message) if message.contains("63 bytes") => "invalid key"
      e => raise e
    }
    outcomes.push((op, result))
  }
  assert_eq(outcomes, [
    ("insert", "invalid key"),
    ("update", "invalid key"),
    ("delete", "invalid key"),
  ])
  assert_eq(active.list(conn), ["original"])
  // The existing read path still uses the backend's identifier rules.
  assert_eq(stale.find(conn, key), Some("original"))
  assert_eq(active.update(conn, key, [("name", @db.Text("renamed"))]), 1)
  assert_eq(active.find(conn, key), Some("renamed"))
  assert_eq(active.delete(conn, key), 1)
  assert_eq(active.count(conn), 0L)
}
