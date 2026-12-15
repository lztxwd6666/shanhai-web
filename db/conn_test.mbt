///|
/// Connection and statement lifecycle tests, against an in-memory database.
///
/// SQLite is driven exactly as an application would drive it; the C side is
/// reached through the same `dlopen` boundary production uses.
test "open memory and exec" {
  let conn = Conn::memory() catch { e => fail("open: \{e}") }
  defer conn.close()
  conn.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)") catch {
    e => fail("create: \{e}")
  }
  conn.exec("INSERT INTO t (name) VALUES ('a')") catch {
    e => fail("insert: \{e}")
  }
  assert_eq(conn.changes(), 1L)
}

///|
test "prepared insert and select" {
  let conn = Conn::memory() catch { e => fail("open: \{e}") }
  defer conn.close()
  conn.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, score REAL)") catch {
    _ => fail("create")
  }
  let insert = conn.prepare("INSERT INTO t (name, score) VALUES (?, ?)") catch {
    _ => fail("prepare insert")
  }
  defer insert.finalize()
  insert.execute([Text("ada"), Real(9.5)]) catch {
    _ => fail("execute")
  }
  let select = conn.prepare("SELECT id, name, score FROM t") catch {
    _ => fail("prepare select")
  }
  defer select.finalize()
  let rows = select.all([]) catch { _ => fail("select") }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].get("name"), Some(Text("ada")))
  assert_eq(rows[0].get("score"), Some(Real(9.5)))
  assert_eq(rows[0].get("id"), Some(Integer(1L)))
}

///|
test "null and blob round trip" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE b (data BLOB, note TEXT)") catch {
    _ => fail("create")
  }
  let ins = conn.prepare("INSERT INTO b VALUES (?, ?)") catch {
    _ => fail("prep")
  }
  defer ins.finalize()
  ins.execute([Blob(b"\x00\x01\xff"), Null]) catch {
    _ => fail("exec")
  }
  let sel = conn.prepare("SELECT data, note FROM b") catch {
    _ => fail("prep2")
  }
  defer sel.finalize()
  let row = sel.first([]) catch { _ => fail("select") }
  match row {
    Some(r) => {
      assert_eq(r.get("data"), Some(Blob(b"\x00\x01\xff")))
      assert_eq(r.get("note"), Some(Null))
    }
    None => fail("expected a row")
  }
}

///|
test "parameter count mismatch is rejected" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE t (a TEXT, b TEXT)") catch {
    _ => fail("create")
  }
  let stmt = conn.prepare("INSERT INTO t VALUES (?, ?)") catch {
    _ => fail("prep")
  }
  defer stmt.finalize()
  let r = Ok(stmt.execute([Text("only")])) catch {
    DbError::Bind(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "transaction rolls back" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE t (a TEXT)") catch {
    _ => fail("create")
  }
  let failed = try {
    conn.transaction(fn(c) -> Unit raise {
      c.exec("INSERT INTO t VALUES ('x')")
      raise DbError::Step("deliberate")
    })
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  let count = conn.prepare("SELECT COUNT(*) AS n FROM t") catch {
    _ => fail("prep")
  }
  defer count.finalize()
  let row = count.first([]) catch { _ => fail("count") }
  match row {
    Some(m) => assert_eq(m.get("n"), Some(Integer(0L)))
    None => fail("expected a count")
  }
}

///|
test "transaction commits" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE t (a TEXT)") catch {
    _ => fail("create")
  }
  conn.transaction(fn(c) -> Unit raise { c.exec("INSERT INTO t VALUES ('y')") }) catch {
    _ => fail("txn")
  }
  assert_eq(conn.changes(), 1L)
}

///|
test "syntax error is a prepare error" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  let r = Ok(conn.prepare("SELECT FROM WHERE")) catch {
    DbError::Prepare(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "ordered rows and duplicate names" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE t (a TEXT)") catch {
    _ => fail("create")
  }
  conn.exec("INSERT INTO t VALUES ('1'), ('2'), ('3')") catch {
    _ => fail("insert")
  }
  let stmt = conn.prepare("SELECT a FROM t ORDER BY a") catch {
    _ => fail("prep")
  }
  defer stmt.finalize()
  let rows = stmt.all([]) catch { _ => fail("select") }
  assert_eq(rows.length(), 3)
  assert_eq(rows[0].get("a"), Some(Text("1")))
  assert_eq(rows[2].get("a"), Some(Text("3")))
}

///|
fn prepare_message(conn : Conn, sql : String) -> String raise {
  try {
    let stmt = conn.prepare(sql)
    stmt.finalize()
    fail("expected prepare to fail")
  } catch {
    DbError::Prepare(message) => message
    e => raise e
  }
}

///|
test "preparing a no-op reports its own error after an unrelated SQLite failure" {
  let conn = Conn::memory()
  defer conn.close()
  for sql in ["", " \t\r\n", "-- note", "/* note */", " ; ; -- note\n ; "] {
    let earlier = prepare_message(conn, "SELECT missing FROM absent_table")
    assert_true(earlier.contains("absent_table"), msg=earlier)
    assert_eq(prepare_message(conn, sql), "SQL contains no statement")
  }
}

///|
test "SQLite prepare compiles the first statement, while exec runs a script" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE notes (n INTEGER); INSERT INTO notes VALUES (7), (9)")
  let stmt = conn.prepare(
    "/* first */ SELECT n FROM notes ORDER BY n; SELECT 42",
  )
  defer stmt.finalize()
  assert_eq(stmt.all([]).map(row => row_int(row, "n")), [Some(7L), Some(9L)])
}
