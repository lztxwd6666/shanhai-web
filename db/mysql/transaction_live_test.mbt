///|
priv suberror TransactionFixtureError {
  CancelWrite
}

///|
test "mysql transaction commits success and rolls back a callback error" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_tx (id BIGINT PRIMARY KEY) ENGINE=InnoDB",
      [],
    ),
  )
  let returned = conn.transaction(tx => {
    ignore(tx.execute("INSERT INTO shanhai_tx VALUES (?)", ["1"]))
    "saved"
  })
  assert_eq(returned, "saved")
  let rejected = try {
    conn.transaction(tx => {
      ignore(tx.execute("INSERT INTO shanhai_tx VALUES (?)", ["2"]))
      raise TransactionFixtureError::CancelWrite
    })
    false
  } catch {
    TransactionFixtureError::CancelWrite => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(conn.query("SELECT id FROM shanhai_tx ORDER BY id", []), [
    [Some("1")],
  ])
}

///|
test "mysql nested helper is rejected without ending outer transaction" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_nested (id BIGINT PRIMARY KEY) ENGINE=InnoDB",
      [],
    ),
  )
  conn.transaction(tx => {
    ignore(tx.execute("INSERT INTO shanhai_nested VALUES (?)", ["3"]))
    let rejected = try {
      tx.transaction(_ => ())
      false
    } catch {
      MysqlError::Query("nested_transaction") => true
      e => raise e
    }
    assert_true(rejected)
    raise TransactionFixtureError::CancelWrite
  }) catch {
    TransactionFixtureError::CancelWrite => ()
    e => raise e
  }
  assert_eq(conn.query("SELECT id FROM shanhai_nested", []), [])
}
