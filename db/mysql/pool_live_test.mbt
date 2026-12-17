///|
fn fixture_pool(database? : String) -> Pool? {
  if !mysql_configured() {
    return None
  }
  let port = @string.parse_int(env_or("SHANHAI_MYSQL_PORT", "3306")) catch {
    _ => 0
  }
  Some(
    Pool::new(
      host=env_or("SHANHAI_MYSQL_HOST", "127.0.0.1"),
      port~,
      user=env_or("SHANHAI_MYSQL_USER", "root"),
      password=env_or("SHANHAI_MYSQL_PASSWORD", ""),
      database=database.unwrap_or(
        env_or("SHANHAI_MYSQL_DATABASE", "shanhai_test"),
      ),
      max_size=1,
    ),
  )
}

///|
fn pool_exhausted(pool : Pool) -> Bool raise {
  try {
    ignore(pool.acquire())
    false
  } catch {
    PoolError::Exhausted => true
    e => raise e
  }
}

///|
test "pool rejects a new loan when exhausted or closed" {
  let pool = Pool::new(
    user="unused",
    password="",
    database="unused",
    max_size=0,
  )
  assert_true(pool_exhausted(pool))
  pool.close()
  pool.close()
  let closed = try {
    ignore(pool.acquire())
    false
  } catch {
    PoolError::Closed => true
    e => raise e
  }
  assert_true(closed)
}

///|
test "MariaDB pool reuses a reset session without reusing its loan wrapper" {
  guard fixture_pool() is Some(pool) else { return }
  defer pool.close()
  let loan = pool.acquire()
  defer pool.release(loan)
  assert_true(pool_exhausted(pool))
  let connection_id = loan.query("SELECT CONNECTION_ID()", [])
  ignore(loan.execute("SET @pool_marker = ?", ["7"]))
  ignore(loan.execute("SET autocommit = 0", []))
  ignore(loan.execute("USE information_schema", []))
  pool.release(loan)
  let next = pool.acquire()
  defer pool.release(next)
  assert_eq(next.query("SELECT CONNECTION_ID()", []), connection_id)
  assert_eq(
    next.query(
      "SELECT DATABASE(), @@autocommit, @pool_marker, @@character_set_client",
      [],
    ),
    [
      [
        Some(env_or("SHANHAI_MYSQL_DATABASE", "shanhai_test")),
        Some("1"),
        None,
        Some("utf8mb4"),
      ],
    ],
  )
  pool.release(loan)
  let stale = try {
    ignore(loan.query("SELECT ?", ["old loan"]))
    false
  } catch {
    MysqlError::Query("connection is closed") => true
    e => raise e
  }
  assert_true(stale)
  pool.close()
  assert_eq(next.query("SELECT ?", ["outstanding"]), [[Some("outstanding")]])
  pool.release(next)
  assert_true(next.closed)
}

///|
test "MariaDB pool retires a session without a restorable database" {
  guard fixture_pool(database="") is Some(pool) else { return }
  defer pool.close()
  let loan = pool.acquire()
  defer pool.release(loan)
  let id = loan.query("SELECT CONNECTION_ID()", [])
  pool.release(loan)
  let next = pool.acquire()
  defer pool.release(next)
  assert_true(next.query("SELECT CONNECTION_ID()", []) != id)
  assert_true(loan.closed)
}
