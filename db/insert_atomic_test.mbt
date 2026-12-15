///|
fn atomic_items(
  decode~ : (@db.Row) -> String? = row => @db.row_text(row, "name"),
) -> Table[String] raise DbError {
  Table::new(
    name="atomic_items",
    id_column="id",
    columns=["id", "name"],
    decode~,
  )
}

///|
test "atomic insert returns defaults and bound values through the descriptor decoder" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMPORARY TABLE atomic_items (id INTEGER PRIMARY KEY, name TEXT NOT NULL DEFAULT 'default')",
  )
  let items = atomic_items()
  assert_eq(items.insert_get_atomic(conn, []), "default")
  assert_eq(items.count(conn), 1L)
  assert_eq(
    items.insert_get_atomic(conn, [("name", @db.Text("O'Brien 山海"))]),
    "O'Brien 山海",
  )
  assert_eq(items.list(conn), ["default", "O'Brien 山海"])
}

///|
test "atomic insert rolls back decoder rejection without changing legacy insert_get" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMPORARY TABLE atomic_items (id INTEGER PRIMARY KEY, name TEXT NOT NULL DEFAULT 'default')",
  )
  let items = atomic_items()
  let rejects = atomic_items(decode=_ => None)
  let values = [("name", @db.Text("rejected"))]
  for strict in [true, false] {
    let rejected = try {
      ignore(
        if strict {
          rejects.insert_get_atomic(conn, values)
        } else {
          rejects.insert_get(conn, values)
        },
      )
      false
    } catch {
      DbError::Decode(_) => true
      _ => false
    }
    assert_eq(items.count(conn), if strict { 0L } else { 1L })
    assert_true(rejected)
  }
}

///|
test "atomic insert rolls back trigger audit work on suppressed RETURNING and preserves outer writes" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMPORARY TABLE atomic_items (id INTEGER PRIMARY KEY, name TEXT NOT NULL DEFAULT 'default')",
  )
  conn.exec("CREATE TEMPORARY TABLE atomic_audit (note TEXT)")

  conn.exec(
    "CREATE TRIGGER skip_atomic_insert BEFORE INSERT ON atomic_items WHEN NEW.name = 'skip' BEGIN INSERT INTO atomic_audit VALUES ('trigger'); SELECT RAISE(IGNORE); END",
  )
  let items = atomic_items()
  let audit = Table::new(
    name="atomic_audit",
    id_column="note",
    columns=["note"],
    decode=row => @db.row_text(row, "note"),
  )
  conn.transaction(fn(c) -> Unit raise {
    c.exec("INSERT INTO atomic_audit VALUES ('outer')")
    let no_row = try {
      ignore(items.insert_get_atomic(c, [("name", @db.Text("skip"))]))
      false
    } catch {
      DbError::Decode(message) => message == "insert returned no row"
      _ => false
    }
    assert_true(no_row)
    assert_eq(audit.list(c), ["outer"])
    assert_eq(items.count(c), 0L)
    assert_eq(
      items.insert_get_atomic(c, [("name", @db.Text("continued"))]),
      "continued",
    )
  })
  assert_eq(audit.list(conn), ["outer"])
  assert_eq(items.list(conn), ["continued"])
}

///|
test "atomic insert preflights projection and declared assignments before I/O" {
  let conn = Conn::memory()
  conn.close()
  let items = atomic_items()
  let no_columns = Table::new(name="atomic_items", id_column="id", columns=[], decode=_ => {
    Some("unused")
  })
  for
    (table, values) in [
      (no_columns, []),
      (items, [("other", @db.Null)]),
      (items, [("name", @db.Null), ("name", @db.Text("duplicate"))]),
    ] {
    let invalid = try {
      ignore(table.insert_get_atomic(conn, values))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
test "SQLite atomic insert handles schema ROLLBACK at its savepoint" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMPORARY TABLE atomic_items (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT ROLLBACK)",
  )
  let items = atomic_items()
  conn.transaction(fn(c) -> Unit raise {
    c.exec("INSERT INTO atomic_items VALUES (1,'outer')")
    let error = try {
      ignore(items.insert_get_atomic(c, [("name", @db.Text("outer"))]))
      false
    } catch {
      DbError::Step(message) => message.contains("UNIQUE")
      _ => false
    }
    assert_true(error)
    assert_eq(items.list(c), ["outer"])
    assert_eq(
      items.insert_get_atomic(c, [("name", @db.Text("other"))]),
      "other",
    )
  })
  assert_eq(items.list(conn), ["outer", "other"])
}
