///|
test "mysql transaction_result only commits returned success" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE result_tx (id INT PRIMARY KEY) ENGINE=InnoDB",
      [],
    ),
  )
  let ok : Result[Int32, String] = conn.transaction_result(tx => {
    ignore(tx.execute("INSERT INTO result_tx VALUES (?)", ["1"]))
    Ok(5)
  })
  assert_eq(ok, Ok(5))
  let declined : Result[Int32, String] = conn.transaction_result(tx => {
    ignore(tx.execute("INSERT INTO result_tx VALUES (?)", ["2"]))
    Err("cancel item")
  })
  assert_eq(declined, Err("cancel item"))
  assert_eq(conn.query("SELECT id FROM result_tx ORDER BY id", []), [
    [Some("1")],
  ])
}

///|
test "mysql pool transaction_result refuses unconfirmed rollback and replaces the loan" {
  guard fixture_pool() is Some(pool) else { return }
  defer pool.close()
  let refused = try {
    let result : Result[Int32, String] = pool.transaction_result(tx => {
      assert_eq(tx.query("SELECT @@in_transaction", []), [[Some("1")]])
      tx.close()
      Err("cancel item")
    })
    ignore(result)
    false
  } catch {
    MysqlError::Query("transaction_rollback_unconfirmed") => true
    error => raise error
  }
  assert_true(refused)
  assert_eq(pool.run(conn => conn.query("SELECT 1", [])), [[Some("1")]])
}
