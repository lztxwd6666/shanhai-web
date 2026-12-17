///|
fn transaction_decision_rows(pool : Pool) -> Array[Value?] raise {
  pool.run(conn => {
    let stmt = conn.prepare("SELECT edition FROM catalog ORDER BY edition")
    defer stmt.finalize()
    stmt.all([]).map(row => row.at(0))
  })
}

///|
test "SQLite explicit transaction decisions return values after commit or rollback" {
  let pool = Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  pool.run(conn => conn.exec("CREATE TABLE catalog (edition INTEGER)"))
  let committed = pool.transaction_decide(conn => {
    conn.exec("INSERT INTO catalog VALUES (1)")
    TransactionDecision::Commit("saved")
  })
  let rolled_back = pool.transaction_decide(conn => {
    conn.exec("INSERT INTO catalog VALUES (2)")
    TransactionDecision::Rollback("discarded")
  })
  assert_eq(committed, "saved")
  assert_eq(rolled_back, "discarded")
  assert_eq(pool.idle_count(), 1)
  assert_eq(transaction_decision_rows(pool), [Some(Integer(1L))])
}

///|
test "SQLite explicit transaction decisions preserve raised application errors" {
  let pool = Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  pool.run(conn => conn.exec("CREATE TABLE catalog (edition INTEGER)"))
  let failed = try {
    let decision : Unit = pool.transaction_decide(conn => {
      conn.exec("INSERT INTO catalog VALUES (1)")
      raise Failure("skip catalog")
    })
    ignore(decision)
    false
  } catch {
    Failure("skip catalog") => true
    error => raise error
  }
  assert_true(failed)
  assert_eq(pool.idle_count(), 1)
  assert_eq(transaction_decision_rows(pool), [])
}
