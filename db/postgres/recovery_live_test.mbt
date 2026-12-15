///|
/// Caught server errors leave a transaction failed until a rollback. A
/// successful COMMIT *round trip* need not mean the writes were committed.
async test "transaction rejects a caught SQL error and leaves the connection reusable" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(conn.execute("CREATE TEMPORARY TABLE tx_items (id int PRIMARY KEY)"))
  let rejected = try {
    conn.transaction(async fn(c) {
      ignore(c.execute("INSERT INTO tx_items VALUES (1)"))
      let duplicate = try {
        ignore(c.execute_params("INSERT INTO tx_items VALUES ($1)", [Int(1L)]))
        false
      } catch {
        PgError::Server(code~, ..) if code == "23505" => true
        _ => false
      }
      assert_true(duplicate)
    })
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(conn.query("SELECT id FROM tx_items"), [])
  assert_eq(conn.execute("INSERT INTO tx_items VALUES (2)"), 1)
}

///|
async test "nested transaction restores its savepoint after a caught statement error" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(conn.execute("CREATE TEMPORARY TABLE tx_save (id int PRIMARY KEY)"))
  conn.transaction(async fn(c) {
    ignore(c.execute("INSERT INTO tx_save VALUES (1)"))
    let rejected = try {
      c.transaction(async fn(inner) {
        ignore(inner.execute("INSERT INTO tx_save VALUES (2)"))
        let _ = inner.execute("INSERT INTO tx_save VALUES (2)") catch {
          PgError::Server(code~, ..) if code == "23505" => 0
          e => raise e
        }
      })
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
    assert_eq(c.execute("INSERT INTO tx_save VALUES (3)"), 1)
  })
  assert_eq(conn.query("SELECT id FROM tx_save ORDER BY id"), [
    [Some("1")],
    [Some("3")],
  ])
}

///|
async test "ordinary SQL errors drain the query cycle before a retry" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(conn.execute("CREATE TEMPORARY TABLE tx_rows (id int PRIMARY KEY)"))
  ignore(conn.execute("INSERT INTO tx_rows VALUES (1)"))
  let duplicate = try {
    ignore(
      conn.query_rows("INSERT INTO tx_rows VALUES ($1) RETURNING id", [Int(1L)]),
    )
    false
  } catch {
    PgError::Server(code~, ..) if code == "23505" => true
    _ => false
  }
  assert_true(duplicate)
  let rows = conn.query_rows("SELECT generate_series(1, $1) AS id", [Int(2000L)])
  assert_eq(rows.length(), 2000)
  assert_eq(rows[1999].get("id"), Some(@db.Integer(2000L)))
}

///|
async test "a callback that explicitly rolls back cannot return a committed result" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let rejected = try {
    ignore(
      conn.transaction(async fn(c) {
        ignore(c.execute("ROLLBACK"))
        42
      }),
    )
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(conn.query("SELECT 42"), [[Some("42")]])
}

///|
async test "unsupported COPY streams raise instead of returning a misleading result" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let refused = try {
    ignore(conn.query("COPY (SELECT 1) TO STDOUT"))
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
  assert_true(conn.closed)
}

///|
async test "a rejected oversized parameter list leaves PostgreSQL available" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let refused = try {
    ignore(conn.query_params("SELECT 1", Array::make(65536, Param::Null)))
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
  assert_eq(conn.query_params("SELECT $1::int", [Int(2L)]), [[Some("2")]])
}

///|
async test "a multi-chunk PostgreSQL row preserves its tail and the next query" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let rows = conn.query_params(
    "SELECT repeat('z', $1) || '山海' UNION ALL SELECT 'tail'",
    [Int(262144L)],
  )
  assert_eq(rows.length(), 2)
  let body = rows[0][0].unwrap()
  assert_eq(body.length(), 262146)
  assert_true(body.has_suffix("zz山海"))
  assert_eq(rows[1][0], Some("tail"))
  assert_eq(conn.query("SELECT 'next'"), [[Some("next")]])
}

///|
suberror CleanupUserError {
  CleanupAbort(Int32)
}

///|
async test "nested PostgreSQL rollback preserves application errors and outer writes" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(conn.execute("CREATE TEMPORARY TABLE tx_cleanup (id int PRIMARY KEY)"))
  conn.transaction(async fn(outer) {
    ignore(outer.execute("INSERT INTO tx_cleanup VALUES (1)"))
    let payload = try {
      outer.transaction(async fn(inner) {
        ignore(inner.execute("INSERT INTO tx_cleanup VALUES (2)"))
        raise CleanupUserError::CleanupAbort(42)
      })
      0
    } catch {
      CleanupUserError::CleanupAbort(value) => value
      e => raise e
    }
    assert_eq(payload, 42)
    assert_eq(outer.query("SELECT id FROM tx_cleanup"), [[Some("1")]])
    ignore(outer.execute("INSERT INTO tx_cleanup VALUES (3)"))
  })
  assert_eq(conn.query("SELECT id FROM tx_cleanup ORDER BY id"), [
    [Some("1")],
    [Some("3")],
  ])
}
