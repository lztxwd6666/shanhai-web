///|
/// Transaction integration tests against a real PostgreSQL server.

///|
async test "a transaction commits" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMPORARY TABLE shanhai_tx (id int)") catch {
      _ => fail("create")
    },
  )
  conn.transaction(async fn(c) {
    ignore(c.execute("INSERT INTO shanhai_tx VALUES (1)"))
    ignore(c.execute("INSERT INTO shanhai_tx VALUES (2)"))
  }) catch {
    _ => fail("transaction")
  }
  let rows = conn.query("SELECT count(*) FROM shanhai_tx") catch {
    _ => fail("count")
  }
  assert_eq(rows[0][0], Some("2"))
}

///|
async test "a raising transaction rolls back" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMPORARY TABLE shanhai_tx_rb (id int)") catch {
      _ => fail("create")
    },
  )
  let raised = try {
    conn.transaction(async fn(c) {
      ignore(c.execute("INSERT INTO shanhai_tx_rb VALUES (1)"))
      raise Failure("deliberate")
    })
    false
  } catch {
    _ => true
  }
  assert_true(raised)
  let rows = conn.query("SELECT count(*) FROM shanhai_tx_rb") catch {
    _ => fail("count")
  }
  assert_eq(rows[0][0], Some("0"))
}

///|
async test "a failed nested transaction rolls back only its savepoint" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  ignore(
    conn.execute("CREATE TEMPORARY TABLE shanhai_tx_nested (id int)") catch {
      _ => fail("create")
    },
  )
  conn.transaction(async fn(c) {
    ignore(c.execute("INSERT INTO shanhai_tx_nested VALUES (1)"))
    let inner_failed = try {
      c.transaction(async fn(inner) {
        ignore(inner.execute("INSERT INTO shanhai_tx_nested VALUES (2)"))
        raise Failure("inner")
      })
      false
    } catch {
      _ => true
    }
    assert_true(inner_failed)
    ignore(c.execute("INSERT INTO shanhai_tx_nested VALUES (3)"))
  }) catch {
    _ => fail("outer transaction")
  }
  let rows = conn.query("SELECT id FROM shanhai_tx_nested ORDER BY id") catch {
    _ => fail("select")
  }
  assert_eq(rows.length(), 2)
  assert_eq(rows[0][0], Some("1"))
  assert_eq(rows[1][0], Some("3"))
}
