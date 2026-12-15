///|
/// Use an anonymous MariaDB routine so the test needs no permanent routines
/// or CREATE ROUTINE privileges on a developer's database.
fn maria_live() -> Conn? raise {
  guard local_conn() is Some(conn) else { return None }
  errdefer conn.close()
  let version = conn.query("SELECT VERSION()", [])
  if version[0][0].unwrap_or("").contains("MariaDB") {
    Some(conn)
  } else {
    conn.close()
    None
  }
}

///|
test "MariaDB query keeps the first result and leaves the connection reusable" {
  guard maria_live() is Some(conn) else { return }
  defer conn.close()
  let rows = conn.query("BEGIN NOT ATOMIC SELECT ?; SELECT ?; END", [
    "first", "later",
  ])
  assert_eq(rows, [[Some("first")]])
  let next = conn.query("SELECT ?", ["ready"]) catch {
    MysqlError::Query(message) => fail("next ordinary query: " + message)
    e => raise e
  }
  assert_eq(next, [[Some("ready")]])
}

///|
test "MariaDB execute discards all rows before the next command" {
  guard maria_live() is Some(conn) else { return }
  defer conn.close()
  assert_eq(
    conn.execute("BEGIN NOT ATOMIC SELECT ?; SELECT ?; END", ["a", "b"]),
    0L,
  )
  let next = conn.query("SELECT ?", ["ready"]) catch {
    MysqlError::Query(message) => fail("next ordinary query: " + message)
    e => raise e
  }
  assert_eq(next, [[Some("ready")]])
}

///|
test "MariaDB reports a later routine error and the connection can be reused" {
  guard maria_live() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE billing_checks (amount int, " +
      "CONSTRAINT positive_amount CHECK (amount > 0))",
      [],
    ),
  )
  let sql = "BEGIN NOT ATOMIC SELECT ?; " +
    "INSERT INTO billing_checks VALUES (?); END"
  for collect in [true, false] {
    let error = try {
      if collect {
        ignore(conn.query(sql, ["first", "-1"]))
      } else {
        ignore(conn.execute(sql, ["first", "-1"]))
      }
      "unexpected success"
    } catch {
      MysqlError::Query(message) => message
      e => raise e
    }
    assert_true(error.contains("positive_amount"), msg=error)
    let count = conn.query("SELECT COUNT(*) FROM billing_checks", []) catch {
      MysqlError::Query(message) =>
        fail("query after later routine error: " + message)
      e => raise e
    }
    assert_eq(count, [[Some("0")]])
  }
}

///|
test "MariaDB keeps a first-result decode error while draining later rows" {
  guard maria_live() is Some(conn) else { return }
  defer conn.close()
  let refused = try {
    ignore(
      conn.query("BEGIN NOT ATOMIC SELECT UNHEX(?); SELECT ?; END", [
        "FF", "later",
      ]),
    )
    false
  } catch {
    MysqlError::Decode(column~) => column == 0
    e => raise e
  }
  assert_true(refused)
  assert_eq(conn.query("SELECT ?", ["ready"]), [[Some("ready")]])
}
