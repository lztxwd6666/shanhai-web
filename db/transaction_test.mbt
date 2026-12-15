///|
fn saved_ids(conn : Conn) -> Array[Value?] raise DbError {
  let stmt = conn.prepare("SELECT id FROM items ORDER BY id")
  defer stmt.finalize()
  stmt.all([]).map(row => row.at(0))
}

///|
test "a failed nested transaction rolls back its entire subtree only" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE items (id INTEGER PRIMARY KEY)")
  let result = conn.transaction(fn(outer) -> Int32 raise {
    outer.exec("INSERT INTO items VALUES (1)")
    let failed = try {
      outer.transaction(fn(inner) -> Unit raise {
        inner.exec("INSERT INTO items VALUES (2)")
        inner.transaction(fn(deeper) -> Unit raise {
          deeper.exec("INSERT INTO items VALUES (3)")
        })
        raise Failure("cancel inner")
      })
      false
    } catch {
      Failure("cancel inner") => true
      _ => false
    }
    assert_true(failed)
    assert_eq(saved_ids(outer), [Some(Integer(1L))])
    outer.transaction(fn(sibling) -> Int32 raise {
      sibling.exec("INSERT INTO items VALUES (4)")
      42
    })
  })
  assert_eq(result, 42)
  assert_eq(saved_ids(conn), [Some(Integer(1L)), Some(Integer(4L))])
}

///|
test "a released SQLite savepoint is still part of the outer transaction" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE items (id INTEGER PRIMARY KEY)")
  let failed = try {
    conn.transaction(fn(outer) -> Unit raise {
      outer.transaction(fn(inner) -> Unit raise {
        inner.exec("INSERT INTO items VALUES (1)")
      })
      raise Failure("cancel outer")
    })
    false
  } catch {
    Failure("cancel outer") => true
    _ => false
  }
  assert_true(failed)
  assert_eq(saved_ids(conn), [])
  conn.transaction(fn(c) -> Unit raise {
    c.exec("INSERT INTO items VALUES (2)")
  })
  assert_eq(saved_ids(conn), [Some(Integer(2L))])
}

///|
test "SQLite nested SQL errors leave an explicitly opened outer transaction in charge" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE items (id INTEGER PRIMARY KEY); BEGIN; INSERT INTO items VALUES (1)",
  )
  let failed = try {
    conn.transaction(fn(inner) -> Unit raise {
      inner.exec("INSERT INTO items VALUES (2)")
      inner.exec("INSERT INTO items VALUES (1)")
    })
    false
  } catch {
    DbError::Step(message) => message.contains("UNIQUE")
    _ => false
  }
  assert_true(failed)
  assert_eq(saved_ids(conn), [Some(Integer(1L))])
  conn.transaction(fn(inner) -> Unit raise {
    inner.exec("INSERT INTO items VALUES (3)")
  })
  assert_eq(saved_ids(conn), [Some(Integer(1L)), Some(Integer(3L))])
  conn.exec("ROLLBACK")
  assert_eq(saved_ids(conn), [])
}

///|
test "a SQLite conflict that rolls back the transaction keeps the original error" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE items (id INTEGER PRIMARY KEY)")
  let failed = try {
    conn.transaction(fn(outer) -> Unit raise {
      outer.exec("INSERT INTO items VALUES (1)")
      outer.transaction(fn(inner) -> Unit raise {
        // SQLite itself discards every savepoint on this kind of conflict.
        inner.exec("INSERT OR ROLLBACK INTO items VALUES (1)")
      })
    })
    false
  } catch {
    DbError::Step(message) => message.contains("UNIQUE")
    _ => false
  }
  assert_true(failed)
  assert_eq(saved_ids(conn), [])
  conn.transaction(fn(c) -> Unit raise {
    c.exec("INSERT INTO items VALUES (2)")
  })
  assert_eq(saved_ids(conn), [Some(Integer(2L))])
}

///|
test "releasing a loan rolls back a nested write under a manual BEGIN" {
  let pool = Pool::new(path=":memory:")
  defer pool.close()
  pool.run(fn(c) -> Unit raise {
    c.exec("CREATE TABLE items (id INTEGER PRIMARY KEY); BEGIN")
    c.transaction(fn(inner) -> Unit raise {
      inner.exec("INSERT INTO items VALUES (1)")
    })
    assert_eq(saved_ids(c), [Some(Integer(1L))])
  })
  assert_eq(pool.run(fn(c) -> Array[Value?] raise { saved_ids(c) }), [])
}

///|
test "a caught SQLite rollback cannot leak an autocommit write from a callback" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE items (id INTEGER PRIMARY KEY ON CONFLICT ROLLBACK)")
  let stmt = conn.prepare("INSERT INTO items VALUES (?)")
  defer stmt.finalize()
  let ending_error = try {
    conn.transaction(fn(_) -> Unit raise {
      stmt.execute([Integer(1L)])
      let duplicate = try {
        stmt.execute([Integer(1L)])
        false
      } catch {
        DbError::Step(message) => message.contains("UNIQUE")
        _ => false
      }
      assert_true(duplicate)
      stmt.execute([Integer(2L)])
    })
    None
  } catch {
    DbError::Step(message) => Some(message)
    e => raise e
  }
  assert_eq(saved_ids(conn), [])
  assert_eq(ending_error, Some("transaction ended inside its callback"))
  stmt.execute([Integer(3L)])
  assert_eq(saved_ids(conn), [Some(Integer(3L))])
}

///|
fn callback_ended(work : () -> Unit raise) -> Bool {
  try {
    work()
    false
  } catch {
    DbError::Step("transaction ended inside its callback") => true
    _ => false
  }
}

///|
test "an implicitly rolled back SQLite savepoint cannot open new work before unwinding" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE items (id INTEGER PRIMARY KEY ON CONFLICT ROLLBACK)")
  let stmt = conn.prepare("INSERT INTO items VALUES (?)")
  defer stmt.finalize()
  conn.exec("BEGIN")
  assert_true(
    callback_ended(fn() -> Unit raise {
      conn.transaction(fn(tx) -> Unit raise {
        stmt.execute([Integer(1L)])
        let duplicate = try {
          tx.transaction(fn(_) -> Unit raise { stmt.execute([Integer(1L)]) })
          false
        } catch {
          DbError::Step(message) => message.contains("UNIQUE")
          _ => false
        }
        assert_true(duplicate)
        stmt.reset()
        assert_true(
          callback_ended(fn() -> Unit raise {
            tx.exec("CREATE TEMP TABLE outside_transaction (id INTEGER)")
          }),
        )
        assert_true(
          callback_ended(fn() -> Unit raise {
            let late = tx.prepare("INSERT INTO items VALUES (?)")
            late.finalize()
          }),
        )
        assert_true(
          callback_ended(fn() -> Unit raise {
            tx.transaction(fn(_) -> Unit raise { stmt.execute([Integer(2L)]) })
          }),
        )
      })
    }),
  )
  assert_eq(saved_ids(conn), [])
  assert_eq(
    conn.transaction(fn(_) -> Int32 raise {
      stmt.execute([Integer(3L)])
      3
    }),
    3,
  )
  assert_eq(saved_ids(conn), [Some(Integer(3L))])
}
