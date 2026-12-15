///|
fn deleted_docs(
  columns~ : Array[String] = ["name"],
  decode~ : (@db.Row) -> String? = row => @db.row_text(row, "name"),
) -> PgTable[String] raise PgError {
  PgTable::new(name="docs", id_column="id", columns~, decode~)
}

///|
async test "delete_get binds an exact text key and returns the removed row" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMPORARY TABLE docs (id text PRIMARY KEY, name text)"),
  )
  ignore(
    conn.execute(
      "INSERT INTO docs VALUES ('doc''1','O''Brien 山海'), ('doc2','kept')",
    ),
  )
  let docs = deleted_docs()
  assert_eq(docs.delete_get(conn, @db.Text("doc'1")), Some("O'Brien 山海"))
  assert_eq(docs.delete_get(conn, @db.Text("doc'1")), None)
  assert_eq(docs.list(conn), ["kept"])
}

///|
async test "delete_get validates the key and nonempty projection before I/O" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let docs = deleted_docs()
  for
    (target, id) in [
      (docs, @db.Null),
      (docs, @db.Real(0.0 / 0.0)),
      (deleted_docs(columns=[]), @db.Integer(1L)),
    ] {
    let invalid = try {
      ignore(target.delete_get(conn, id))
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
async test "delete_get rolls back a nonunique key without calling the decoder" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(conn.execute("CREATE TEMPORARY TABLE docs (id integer, name text)"))
  ignore(
    conn.execute(
      "INSERT INTO docs VALUES (1,'first'), (1,'second'), (2,'untouched')",
    ),
  )
  let mut seen = 0
  let docs = deleted_docs(decode=row => {
    seen = seen + 1
    @db.row_text(row, "name")
  })
  let multiple = try {
    ignore(docs.delete_get(conn, @db.Integer(1L)))
    false
  } catch {
    PgError::Invalid(message) => message.contains("multiple")
    _ => false
  }
  assert_eq(docs.count(conn), 3L)
  assert_eq(seen, 0)
  assert_true(multiple)
}

///|
async test "delete_get rolls back decoder rejection and database deletion of dependent rows" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()

  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE docs (id INTEGER PRIMARY KEY, name text)",
    ),
  )
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE notes (doc_id INTEGER REFERENCES docs(id) ON DELETE CASCADE)",
    ),
  )
  ignore(conn.execute("INSERT INTO docs VALUES (1,'original')"))
  ignore(conn.execute("INSERT INTO notes VALUES (1)"))
  let docs = deleted_docs()
  let rejecting = deleted_docs(decode=_ => None)
  let notes = PgTable::new(
    name="notes",
    id_column="doc_id",
    columns=["doc_id"],
    decode=row => @db.row_int(row, "doc_id"),
  )
  conn.transaction(async fn(c) {
    ignore(c.execute("INSERT INTO docs VALUES (2,'outer')"))
    let decode = try {
      ignore(rejecting.delete_get(c, @db.Integer(1L)))
      false
    } catch {
      PgError::Decode(_) => true
      _ => false
    }
    assert_true(decode)
    assert_eq(docs.list(c), ["original", "outer"])
    assert_eq(notes.list(c), [1L])
  })
  assert_eq(docs.list(conn), ["original", "outer"])
  assert_eq(docs.delete_get(conn, @db.Integer(1L)), Some("original"))
  assert_eq(notes.list(conn), [])
  assert_eq(docs.list(conn), ["outer"])
}
