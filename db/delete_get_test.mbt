///|
fn deleted_docs(
  columns~ : Array[String] = ["name"],
  decode~ : (@db.Row) -> String? = row => @db.row_text(row, "name"),
) -> Table[String] raise DbError {
  Table::new(name="docs", id_column="id", columns~, decode~)
}

///|
test "delete_get binds an exact text key and returns the removed row" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TEMPORARY TABLE docs (id text PRIMARY KEY, name text)")
  conn.exec(
    "INSERT INTO docs VALUES ('doc''1','O''Brien 山海'), ('doc2','kept')",
  )
  let docs = deleted_docs()
  assert_eq(docs.delete_get(conn, @db.Text("doc'1")), Some("O'Brien 山海"))
  assert_eq(docs.delete_get(conn, @db.Text("doc'1")), None)
  assert_eq(docs.list(conn), ["kept"])
}

///|
test "delete_get validates the key and nonempty projection before I/O" {
  let conn = Conn::memory()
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
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
test "delete_get rolls back a nonunique key without calling the decoder" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TEMPORARY TABLE docs (id integer, name text)")
  conn.exec(
    "INSERT INTO docs VALUES (1,'first'), (1,'second'), (2,'untouched')",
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
    DbError::Step(message) => message.contains("multiple")
    _ => false
  }
  assert_eq(docs.count(conn), 3L)
  assert_eq(seen, 0)
  assert_true(multiple)
}

///|
test "delete_get rolls back decoder rejection and database deletion of dependent rows" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("PRAGMA foreign_keys = ON")
  conn.exec("CREATE TEMPORARY TABLE docs (id INTEGER PRIMARY KEY, name text)")
  conn.exec(
    "CREATE TEMPORARY TABLE notes (doc_id INTEGER REFERENCES docs(id) ON DELETE CASCADE)",
  )
  conn.exec("INSERT INTO docs VALUES (1,'original')")
  conn.exec("INSERT INTO notes VALUES (1)")
  let docs = deleted_docs()
  let rejecting = deleted_docs(decode=_ => None)
  let notes = Table::new(name="notes", id_column="doc_id", columns=["doc_id"], decode=row => {
    @db.row_int(row, "doc_id")
  })
  conn.transaction(fn(c) -> Unit raise {
    c.exec("INSERT INTO docs VALUES (2,'outer')")
    let decode = try {
      ignore(rejecting.delete_get(c, @db.Integer(1L)))
      false
    } catch {
      DbError::Decode(_) => true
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

///|
test "delete key_returning_sql uses a validated guard and bound key in both dialects" {
  let id = @db.Text("doc'1")
  for
    (style, expected) in [
      (@db.Question, "DELETE FROM main.docs WHERE id = ? RETURNING name"),
      (@db.Dollar, "DELETE FROM main.docs WHERE id = $1 RETURNING name"),
    ] {
    let sql = Delete::key_returning_sql("main.docs", "id", id, ["name"], style~)
    assert_eq(sql.text, expected)
    assert_eq(sql.params, [id])
  }
  for
    (key, columns) in [("docs.id", ["name"]), ("id", []), ("id", ["docs.name"])] {
    let invalid = try {
      ignore(Delete::key_returning_sql("main.docs", key, id, columns))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}
