///|
fn update_docs(
  columns~ : Array[String] = ["name"],
  reject~ : Bool = false,
) -> Table[String] raise DbError {
  Table::new(name="docs", id_column="id", columns~, decode=row => {
    if reject {
      None
    } else {
      row_text(row, "name")
    }
  })
}

///|
test "update_get binds a text key and returns the descriptor-decoded updated row" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMPORARY TABLE docs (id text PRIMARY KEY, name text, note text)",
  )
  conn.exec(
    "INSERT INTO docs VALUES ('doc''1','old',NULL), ('doc2','second',NULL)",
  )
  let docs = update_docs()
  let row = docs.update_get(conn, @db.Text("doc'1"), [
    ("name", @db.Text("O'Brien 山海")),
  ])
  assert_eq(row, Some("O'Brien 山海"))
  assert_eq(
    docs.update_get(conn, @db.Text("missing"), [("name", @db.Text("absent"))]),
    None,
  )
  assert_eq(docs.list(conn), ["O'Brien 山海", "second"])
}

///|
test "update_get validates assignments and keys before I/O" {
  let conn = Conn::memory()
  conn.close()
  let docs = update_docs()
  let name = ("name", @db.Text("new"))
  for
    (id, values) in [
      (@db.Null, [name]),
      (@db.Real(0.0 / 0.0), [name]),
      (@db.Integer(1L), []),
      (@db.Integer(1L), [("note", @db.Null)]),
      (@db.Integer(1L), [name, name]),
    ] {
    let rejected = try {
      ignore(docs.update_get(conn, id, values))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "update_get rolls back every match when the key is not unique" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TEMPORARY TABLE docs (id integer, name text)")
  conn.exec(
    "INSERT INTO docs VALUES (1,'first'), (1,'second'), (2,'untouched')",
  )
  let docs = update_docs()
  let many = try {
    ignore(
      docs.update_get(conn, @db.Integer(1L), [("name", @db.Text("changed"))]),
    )
    false
  } catch {
    DbError::Step(message) => message.contains("multiple")
    _ => false
  }
  assert_eq(docs.count_where(conn, [@db.Eq("name", @db.Text("changed"))]), 0L)
  assert_true(many)
  assert_eq(docs.count(conn), 3L)
}

///|
test "update_get rolls back decode or uniqueness failures without discarding outer writes" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMPORARY TABLE docs (id INTEGER PRIMARY KEY, name text UNIQUE ON CONFLICT ROLLBACK)",
  )
  conn.exec("INSERT INTO docs VALUES (1,'original')")
  let docs = update_docs()
  let rejecting = update_docs(reject=true)
  conn.transaction(fn(c) -> Unit raise {
    c.exec("INSERT INTO docs VALUES (2,'outer')")
    let decode = try {
      ignore(
        rejecting.update_get(c, @db.Integer(1L), [("name", @db.Text("changed"))]),
      )
      false
    } catch {
      DbError::Decode(_) => true
      _ => false
    }
    assert_true(decode)
    assert_eq(docs.list(c), ["original", "outer"])
    let conflict = try {
      ignore(docs.update_get(c, @db.Integer(1L), [("name", @db.Text("outer"))]))
      false
    } catch {
      DbError::Step(message) => message.contains("UNIQUE")
      _ => false
    }
    assert_true(conflict)
    assert_eq(docs.list(c), ["original", "outer"])
    assert_eq(
      docs.update_get(c, @db.Integer(1L), [("name", @db.Text("new"))]),
      Some("new"),
    )
  })
  assert_eq(docs.list(conn), ["new", "outer"])
}

///|
test "key_returning_sql bounds update params and binds the key after SET" {
  let values = [("name", @db.Text("O'Brien")), ("note", @db.Null)]
  for
    (style, text) in [
      (
        @db.Question,
        "UPDATE OR ABORT main.docs SET name = ?, note = ? WHERE id = ? RETURNING name, note",
      ),
      (
        @db.Dollar,
        "UPDATE main.docs SET name = $1, note = $2 WHERE id = $3 RETURNING name, note",
      ),
    ] {
    let sql = Update::key_returning_sql(
      "main.docs",
      "id",
      @db.Text("doc'1"),
      values,
      ["name", "note"],
      style~,
    )
    assert_eq(sql.text, text)
    assert_eq(sql.params, [@db.Text("O'Brien"), @db.Null, @db.Text("doc'1")])
  }
  for
    (id_column, columns) in [
      ("docs.id", ["name"]),
      ("id", []),
      ("id", ["docs.name"]),
    ] {
    let invalid = try {
      ignore(
        Update::key_returning_sql(
          "main.docs",
          id_column,
          @db.Integer(1L),
          values,
          columns,
        ),
      )
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
test "SQLite update_get None does not undo side effects of a suppressing trigger" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE docs (id INTEGER PRIMARY KEY, name TEXT); " +
    "INSERT INTO docs VALUES (1,'original'); CREATE TABLE audit (note TEXT); " +
    "CREATE TRIGGER skip_edit BEFORE UPDATE ON docs BEGIN " +
    "INSERT INTO audit VALUES ('skipped'); SELECT RAISE(IGNORE); END",
  )
  let docs = update_docs()
  assert_eq(
    docs.update_get(conn, @db.Integer(1L), [("name", @db.Text("new"))]),
    None,
  )
  assert_eq(docs.find(conn, @db.Integer(1L)), Some("original"))
  let stmt = conn.prepare("SELECT note FROM audit")
  defer stmt.finalize()
  assert_eq(stmt.all([]).map(row => row.at(0)), [Some(@db.Text("skipped"))])
}
