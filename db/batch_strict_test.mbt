///|
fn conflict_items(conn : Conn, rollback : Bool) -> Table[String] raise DbError {
  if rollback {
    conn.exec(
      "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT ROLLBACK)",
    )
  } else {
    conn.exec(
      "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT REPLACE)",
    )
  }
  conn.exec("INSERT INTO items VALUES (1, 'original')")
  Table::new(name="items", id_column="id", columns=["id", "name"], decode=row => {
    row_text(row, "name")
  })
}

///|
fn item_fields(id : Int64, name : String) -> Array[(String, Value)] {
  [("id", Integer(id)), ("name", Text(name))]
}

///|
fn check_strict_conflict(rollback : Bool) -> Unit raise {
  let conn = Conn::memory()
  defer conn.close()
  let items = conflict_items(conn, rollback)
  conn.transaction(fn(c) -> Unit raise {
    ignore(items.insert(c, item_fields(2L, "outer")))
    let conflict = try {
      ignore(
        items.insert_many_strict(c, [
          item_fields(3L, "partial"),
          item_fields(4L, "original"),
        ]),
      )
      false
    } catch {
      DbError::Step(message) => message.contains("UNIQUE")
      _ => false
    }
    assert_eq(
      items.find(c, Integer(1L)),
      Some("original"),
      msg="existing row lost",
    )
    assert_eq(items.find(c, Integer(2L)), Some("outer"), msg="outer write lost")
    assert_eq(items.find(c, Integer(3L)), None, msg="partial batch survived")
    assert_true(conflict)
    assert_eq(
      items.insert_many_strict(c, [
        item_fields(3L, "O'Brien"),
        item_fields(4L, "山海"),
      ]),
      2L,
    )
  })
  assert_eq(items.list(conn), ["original", "outer", "O'Brien", "山海"])
}

///|
test "strict SQLite insert_many rejects REPLACE without discarding existing rows" {
  check_strict_conflict(false)
}

///|
test "strict SQLite insert_many overrides schema ROLLBACK to preserve the outer transaction" {
  check_strict_conflict(true)
}

///|
test "default SQLite insert_many still honors schema REPLACE" {
  let conn = Conn::memory()
  defer conn.close()
  let items = conflict_items(conn, false)
  assert_eq(
    items.insert_many(conn, [
      item_fields(2L, "original"),
      item_fields(3L, "new"),
    ]),
    2L,
  )
  assert_eq(items.find(conn, Integer(1L)), None)
  assert_eq(items.find(conn, Integer(2L)), Some("original"))
  assert_eq(items.find(conn, Integer(3L)), Some("new"))
}

///|
test "strict SQLite insert_many validates shape and declaration before opening the transaction" {
  let conn = Conn::memory()
  let items = conflict_items(conn, false)
  conn.close()
  let row = item_fields(2L, "original")
  for rows in [[], [[]], [[("note", @db.Null)]], [row, [row[0]]]] {
    let invalid = try {
      ignore(items.insert_many_strict(conn, rows))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}
