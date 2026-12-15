///|
async test "PostgreSQL typed write targets cannot silently truncate to an existing column" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let existing = "c".repeat(63)
  let alternate = existing + "x"
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE write_names (id int PRIMARY KEY, " +
      existing +
      " text)",
    ),
  )
  ignore(
    conn.execute_params("INSERT INTO write_names VALUES ($1,$2)", [
      Int(1L),
      Text("original"),
    ]),
  )
  let writes = PgTable::new(
    name="write_names",
    id_column="id",
    columns=[existing, alternate],
    decode=row => @db.row_text(row, existing),
  )
  let rejected = try {
    ignore(writes.update(conn, @db.Integer(1L), [(alternate, @db.Text("bad"))]))
    false
  } catch {
    PgError::Invalid(message) => message.contains("63 bytes")
    e => raise e
  }
  assert_eq(writes.find(conn, @db.Integer(1L)), Some("original"))
  assert_true(rejected)
  assert_eq(
    writes.update(conn, @db.Integer(1L), [(existing, @db.Text("allowed"))]),
    1,
  )
  // Both ordinary reads and filters retain server identifier semantics.
  assert_eq(writes.list_where(conn, [@db.Eq(alternate, @db.Text("allowed"))]), [
    "allowed",
  ])
}

///|
async test "long declared PostgreSQL assignment targets fail before callback or I/O" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let long = "x".repeat(64)
  let table = PgTable::new(name="write_names", id_column="id", columns=[long], decode=row => {
    @db.row_text(row, long)
  })
  let values = [(long, @db.Text("Ada"))]
  let key = @db.Integer(1L)
  for
    kind in [
      "insert", "insert_many", "insert_get", "update", "update_filter", "update_get",
      "update_many", "upsert",
    ] {
    let invalid = try {
      match kind {
        "insert" => ignore(table.insert(conn, values))
        "insert_many" => ignore(table.insert_many(conn, [values]))
        "insert_get" => ignore(table.insert_get(conn, values))
        "update" => ignore(table.update(conn, key, values))
        "update_filter" =>
          ignore(
            table.update_filter(
              conn,
              values,
              @db.Filter::pred(@db.Eq("id", key)),
            ),
          )
        "update_get" => ignore(table.update_get(conn, key, values))
        "update_many" => ignore(table.update_many(conn, [(1L, values)]))
        _ => ignore(table.upsert(conn, values, action=@db.DoNothing))
      }
      false
    } catch {
      PgError::Invalid(message) => message.contains("63 bytes")
      _ => false
    }
    assert_true(invalid, msg=kind)
  }
}

///|
async test "typed PostgreSQL write target length is checked before validation callbacks" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let long = "x".repeat(64)
  let table = PgTable::new(name="write_names", id_column="id", columns=[long], decode=row => {
    @db.row_text(row, long)
  })
  let values = [(long, @db.Text("Ada"))]
  let mut called = false
  let validate = (_ : @db.Row) => {
    called = true
    []
  }
  for update in [false, true] {
    let invalid = try {
      if update {
        ignore(
          table.update_where_validated(
            conn,
            values,
            [@db.Eq("id", @db.Integer(1L))],
            validate~,
          ),
        )
      } else {
        ignore(table.insert_validated(conn, values, validate~))
      }
      false
    } catch {
      PgError::Invalid(message) => message.contains("63 bytes")
      _ => false
    }
    assert_true(invalid)
  }
  assert_false(called)
}
