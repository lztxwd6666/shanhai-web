///|
/// Lifecycle regression tests.

///|
test "a closed connection reports a clear error" {
  let conn = Conn::memory() catch { _ => fail("open") }
  conn.close()
  let message = try {
    conn.exec("SELECT 1")
    "no error"
  } catch {
    DbError::Open(m) => m
    e => "wrong error: \{e}"
  }
  assert_eq(message, "connection is closed")
}

///|
test "the SQLite pool only accepts its own outstanding loan once" {
  let pool = Pool::new(path=":memory:")
  let other = Pool::new(path=":memory:")
  defer pool.close()
  defer other.close()
  let conn = pool.acquire()
  let native_handle = conn.handle
  conn.exec("CREATE TABLE notes (id INTEGER)")
  other.release(conn)
  assert_eq(other.idle_count(), 0)
  pool.release(conn)
  pool.release(conn)
  assert_eq(pool.idle_count(), 1)
  assert_eq(pool.live_count(), 1)
  let again = pool.acquire()
  assert_true(conn.closed)
  assert_eq(again.handle, native_handle)
  again.exec("INSERT INTO notes VALUES (1)")
  pool.close()
  pool.close()
  assert_eq(pool.live_count(), 1)
  pool.release(again)
  pool.release(again)
  assert_true(again.closed)
  assert_eq(pool.live_count(), 0)
  assert_eq(pool.idle_count(), 0)
}

///|
test "SQLite releases roll back unfinished work without losing the memory database" {
  let pool = Pool::new(path=":memory:")
  defer pool.close()
  let first = pool.acquire()
  first.exec("CREATE TABLE notes (id INTEGER); INSERT INTO notes VALUES (1)")
  first.exec("BEGIN; INSERT INTO notes VALUES (2)")
  pool.release(first)
  let raised = try {
    pool.run(fn(c) -> Unit raise {
      c.exec("BEGIN; INSERT INTO notes VALUES (3)")
      raise Failure("cancelled")
    })
    false
  } catch {
    Failure("cancelled") => true
    _ => false
  }
  assert_true(raised)
  let ids = pool.run(fn(c) -> Array[Value?] raise {
    let stmt = c.prepare("SELECT id FROM notes ORDER BY id")
    defer stmt.finalize()
    stmt.all([]).map(row => row.at(0))
  })
  assert_eq(ids, [Some(Integer(1L))])
  assert_eq(pool.live_count(), 1)
  assert_eq(pool.idle_count(), 1)
}

///|
test "finalized SQLite statements reject further binds, resets and steps" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE tickets (id INTEGER PRIMARY KEY); INSERT INTO tickets VALUES (7)",
  )
  let stmt = conn.prepare("SELECT id FROM tickets")
  stmt.finalize()
  stmt.finalize()
  // An unrelated operation can set the native adapter's last error.
  let duplicate = try {
    conn.exec("INSERT INTO tickets VALUES (7)")
    false
  } catch {
    DbError::Step(message) => message.contains("UNIQUE")
    e => raise e
  }
  assert_true(duplicate)
  let actual = []
  for name in ["bind0", "bind1", "reset", "step", "execute", "all", "first"] {
    let error = try {
      match name {
        "bind0" => stmt.bind([])
        "bind1" => stmt.bind([Integer(7L)])
        "reset" => stmt.reset()
        "step" => ignore(stmt.step())
        "execute" => stmt.execute([])
        "all" => ignore(stmt.all([]))
        "first" => ignore(stmt.first([]))
        _ => abort("unexpected lifecycle method")
      }
      "no error"
    } catch {
      DbError::Bind(message) => "bind: " + message
      DbError::Step(message) => "step: " + message
      e => raise e
    }
    actual.push((name, error))
  }
  assert_eq(actual, [
    ("bind0", "bind: statement is finalized"),
    ("bind1", "bind: statement is finalized"),
    ("reset", "bind: statement is finalized"),
    ("step", "step: statement is finalized"),
    ("execute", "bind: statement is finalized"),
    ("all", "bind: statement is finalized"),
    ("first", "bind: statement is finalized"),
  ])
  assert_eq(stmt.parameter_count(), 0)
  assert_eq(stmt.row().length(), 0)
  let check = conn.prepare("SELECT id FROM tickets")
  defer check.finalize()
  assert_eq(check.first([]).map(row => row.at(0)), Some(Some(Integer(7L))))
}

///|
fn closed_stmt_outcome(
  action : () -> Unit raise,
  success~ : String = "operation succeeded",
) -> String raise {
  try {
    action()
    success
  } catch {
    DbError::Open(message) => message
    DbError::Step(message) => "step error: " + message
    DbError::Bind(message) => "bind error: " + message
    e => raise e
  }
}

///|
test "a returned SQLite loan cannot release or use the next borrow" {
  let pool = Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  let first = pool.acquire()
  first.exec(
    "CREATE TEMP TABLE notes (id INTEGER); INSERT INTO notes VALUES (7)",
  )
  let previous = first.prepare("SELECT id FROM notes")
  defer previous.finalize()
  pool.release(first)
  let current = pool.acquire()
  defer pool.release(current)

  // Delayed cleanup of an earlier loan must not return or close this one.
  pool.release(first)
  let exhausted = try {
    let unexpected = pool.acquire()
    pool.release(unexpected)
    false
  } catch {
    PoolError::Exhausted => true
    err => raise err
  }
  assert_true(exhausted)
  assert_eq(pool.idle_count(), 0)
  assert_eq(
    closed_stmt_outcome(() => first.exec("SELECT 1")),
    "connection is closed",
  )
  assert_eq(
    closed_stmt_outcome(() => ignore(previous.step())),
    "connection is closed",
  )
  previous.finalize()
  first.close()
  let read = current.prepare("SELECT id FROM notes")
  defer read.finalize()
  assert_eq(read.first([]).map(row => row.at(0)), Some(Some(Integer(7L))))
}

///|
test "SQLite statements cannot run after their owning connection closes" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE notes (id INTEGER PRIMARY KEY)")
  let pending = conn.prepare("INSERT INTO notes VALUES (?)")
  defer pending.finalize()
  pending.bind([Integer(7L)])
  let read = conn.prepare_one("SELECT id FROM notes ORDER BY id")
  defer read.finalize()
  conn.close()
  conn.close()

  let errors = [
    closed_stmt_outcome(
      () => assert_eq(pending.step(), StepResult::Done),
      success="write completed",
    ),
    closed_stmt_outcome(() => read.bind([])),
    closed_stmt_outcome(() => read.reset()),
    closed_stmt_outcome(() => pending.execute([Integer(8L)])),
    closed_stmt_outcome(() => ignore(read.first([]))),
    closed_stmt_outcome(() => ignore(read.all([]))),
  ]
  assert_eq(errors, Array::make(6, "connection is closed"))
  pending.finalize()
  read.finalize()
  assert_eq(pending.parameter_count(), 0)
  assert_eq(read.row().length(), 0)
}
