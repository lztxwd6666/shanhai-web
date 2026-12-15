///|
test "invalid MySQL port and timeout fail before a network operation" {
  for port in [-1, 0, 65536] {
    let rejected = try {
      Conn::open(port~, user="app", password="", database="app").close()
      false
    } catch {
      MysqlError::Connect(msg) => msg.contains("port")
      _ => false
    }
    assert_true(rejected)
  }
  let rejected = try {
    Conn::open(user="app", password="", database="app", read_timeout_ms=0).close()
    false
  } catch {
    MysqlError::Connect(msg) => msg.contains("timeout")
    _ => false
  }
  assert_true(rejected)
}

///|
test "closed MySQL connections report a local query or encoding error" {
  guard local_conn() is Some(conn) else { return }
  conn.close()
  conn.close()
  let query = try {
    ignore(conn.query("SELECT 1", []))
    ""
  } catch {
    MysqlError::Query(msg) => msg
    _ => "unexpected error"
  }
  let encode = try {
    ignore(conn.quote("hello"))
    ""
  } catch {
    MysqlError::Encode(msg) => msg
    _ => "unexpected error"
  }
  assert_eq(query, "connection is closed")
  assert_eq(encode, "connection is closed")
}
