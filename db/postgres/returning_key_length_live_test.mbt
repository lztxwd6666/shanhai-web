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
