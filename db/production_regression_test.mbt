///|
/// Regression tests for the production-readiness review (2026-12).
///
/// Each test pins a defect that shipped in 1.0.0, so a later refactor cannot
/// reintroduce it silently.
///
/// | Defect | Test |
/// |---|---|
/// | `max_size` not enforced | `pool never exceeds max_size` |
/// | closed connection re-enters the pool | `release refuses a closed connection` |
/// | pool has no close state | `acquire after close is an error` |
/// | statement not reset between runs | `execute can run twice without reset` |
/// | duplicate column names collapse | `row keeps every column` |
/// | `exec` caps SQL at 8 KiB | `exec handles SQL over 8 KiB` |
/// | step errors carry no message | `constraint violation carries its message` |

///|
test "pool never exceeds max_size" {
  let pool = Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  let a = pool.acquire() catch { _ => fail("acquire 1") }
  let second = try {
    let c = pool.acquire()
    c.close()
    false
  } catch {
    PoolError::Exhausted => true
    _ => false
  }
  assert_true(second)
  // Releasing brings the pool back within the cap.
  pool.release(a)
  let again = pool.acquire() catch { _ => fail("acquire after release") }
  pool.release(again)
}

///|
test "release refuses a closed connection" {
  let pool = Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  let conn = pool.acquire() catch { _ => fail("acquire") }
  conn.close()
  pool.release(conn)
  // The dead handle must not come back out.
  let next = pool.acquire() catch { _ => fail("acquire 2") }
  assert_true(next.handle != 0L)
  pool.release(next)
}

///|
test "acquire after close is an error" {
  let pool = Pool::new(path=":memory:", max_size=1)
  let conn = pool.acquire() catch { _ => fail("acquire") }
  pool.release(conn)
  pool.close()
  let rejected = try {
    let c = pool.acquire()
    c.close()
    false
  } catch {
    PoolError::Closed => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "run returns the body value" {
  let pool = Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  let n = pool.run(fn(c) -> Int32 raise {
    c.exec("CREATE TABLE t (a)")
    42
  }) catch {
    _ => fail("run")
  }
  assert_eq(n, 42)
}

///|
test "execute can run twice without reset" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE t (a INTEGER)") catch {
    _ => fail("create")
  }
  let ins = conn.prepare("INSERT INTO t VALUES (?)") catch { _ => fail("prep") }
  defer ins.finalize()
  ins.execute([Integer(1L)]) catch {
    _ => fail("first")
  }
  ins.execute([Integer(2L)]) catch {
    e => fail("second: \{e}")
  }
  let count = conn.prepare("SELECT COUNT(*) AS n FROM t") catch {
    _ => fail("c")
  }
  defer count.finalize()
  let row = count.first([]) catch { _ => fail("count") }
  match row {
    Some(m) =>
      match m.get("n") {
        Some(v) => assert_eq(v.as_int(), Some(2L))
        None => fail("no count")
      }
    None => fail("no row")
  }
}

///|
test "all and first can run twice without reset" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE t (a INTEGER)") catch {
    _ => fail("create")
  }
  conn.exec("INSERT INTO t VALUES (1), (2)") catch {
    _ => fail("ins")
  }
  let sel = conn.prepare("SELECT a FROM t ORDER BY a") catch {
    _ => fail("prep")
  }
  defer sel.finalize()
  let first_run = sel.all([]) catch { _ => fail("all 1") }
  let second_run = sel.all([]) catch { _ => fail("all 2") }
  assert_eq(first_run.length(), 2)
  assert_eq(second_run.length(), 2)
  let one = sel.first([]) catch { _ => fail("first 1") }
  let two = sel.first([]) catch { _ => fail("first 2") }
  assert_true(one is Some(_))
  assert_true(two is Some(_))
}

///|
test "row keeps every column" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE a (id INTEGER)") catch {
    _ => fail("c1")
  }
  conn.exec("CREATE TABLE b (id INTEGER)") catch {
    _ => fail("c2")
  }
  conn.exec("INSERT INTO a VALUES (1)") catch {
    _ => fail("i1")
  }
  conn.exec("INSERT INTO b VALUES (2)") catch {
    _ => fail("i2")
  }
  let stmt = conn.prepare("SELECT a.id, b.id FROM a, b") catch {
    _ => fail("prep")
  }
  defer stmt.finalize()
  let row = stmt.first([]) catch { _ => fail("sel") }
  match row {
    Some(m) => assert_eq(m.length(), 2)
    None => fail("no row")
  }
}

///|
test "exec handles SQL over 8 KiB" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  // A CREATE TABLE with a wide column list, padded past the old 8 KiB stack buffer.
  let columns = []
  for i in 0..<900 {
    columns.push("c\{i} INTEGER")
  }
  let sql = "CREATE TABLE wide (" + columns.join(",") + ")"
  assert_true(sql.length() > 8000, msg="sql is \{sql.length()} bytes")
  conn.exec(sql) catch {
    e => fail("exec: \{e}")
  }
  // The table exists and is queryable.
  let stmt = conn.prepare("SELECT COUNT(*) AS n FROM wide") catch {
    _ => fail("prep")
  }
  defer stmt.finalize()
  let row = stmt.first([]) catch { _ => fail("first") }
  assert_true(row is Some(_))
}

///|
test "constraint violation carries its message" {
  let conn = Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE t (a INTEGER UNIQUE)") catch {
    _ => fail("create")
  }
  let ins = conn.prepare("INSERT INTO t VALUES (?)") catch { _ => fail("prep") }
  defer ins.finalize()
  ins.execute([Integer(1L)]) catch {
    _ => fail("first")
  }
  let message = try {
    ins.execute([Integer(1L)])
    "no error"
  } catch {
    DbError::Step(m) => m
    e => "wrong error: \{e}"
  }
  assert_true(message.contains("UNIQUE"))
}

///|
test "a step error does not leak another connection's message" {
  let a = Conn::memory() catch { _ => fail("open") }
  defer a.close()
  let b = Conn::memory() catch { _ => fail("open2") }
  defer b.close()
  // Poison the global error buffer through a failure on `a`.
  let r = try {
    a.exec("BOGUS SYNTAX")
    false
  } catch {
    _ => true
  }
  assert_true(r)
  b.exec("CREATE TABLE t (a INTEGER UNIQUE)") catch {
    _ => fail("create")
  }
  let ins = b.prepare("INSERT INTO t VALUES (?)") catch { _ => fail("p") }
  defer ins.finalize()
  ins.execute([Integer(1L)]) catch {
    _ => fail("first")
  }
  let message = try {
    ins.execute([Integer(1L)])
    "no error"
  } catch {
    DbError::Step(m) => m
    e => "wrong error: \{e}"
  }
  assert_true(message.contains("UNIQUE"))
}
