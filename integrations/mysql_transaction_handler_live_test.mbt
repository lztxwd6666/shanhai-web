///|
fn mysql_handler_fixture() -> @mysql.Pool? raise {
  guard @env.get_env_var("SHANHAI_MYSQL_HANDLER_TEST_DATABASE")
    is Some(database) &&
    !database.is_empty() else {
    return None
  }
  let port = @string.parse_int(
    @env.get_env_var("SHANHAI_MYSQL_PORT").unwrap_or("3306"),
  )
  Some(
    @mysql.Pool::new(
      host="127.0.0.1",
      port~,
      database~,
      user=@env.get_env_var("SHANHAI_MYSQL_USER").unwrap_or("root"),
      password=@env.get_env_var("SHANHAI_MYSQL_PASSWORD").unwrap_or(""),
      max_size=1,
    ),
  )
}

///|
async test "MySQL handler uses explicit buffered decisions on one owned request lease" {
  guard mysql_handler_fixture() is Some(pool) else { return }
  defer pool.close()
  pool.run(conn => {
    ignore(conn.execute("DROP TABLE IF EXISTS shanhai_handler_demo", []))
    ignore(
      conn.execute(
        "CREATE TABLE shanhai_handler_demo (id INT PRIMARY KEY) ENGINE=InnoDB",
        [],
      ),
    )
  })
  let cases : Array[(String, @db.TransactionDecision[@web.Response], Int32)] = [
    ("1", Commit(@web.Response::new(409)), 409),
    ("2", Rollback(@web.Response::new(200)), 200),
  ]
  for (id, decision, expected) in cases {
    let handler = @integrations.mysql_transaction_handler(pool, (request, conn) => {
      assert_eq(request.path(), "/catalog")
      ignore(conn.execute("INSERT INTO shanhai_handler_demo VALUES (?)", [id]))
      decision
    })
    assert_eq(
      handler(catalog_transaction_request()).inner().status().code,
      expected,
    )
  }
  let stream = @integrations.mysql_transaction_handler(pool, (_, conn) => {
    ignore(conn.execute("INSERT INTO shanhai_handler_demo VALUES (?)", ["3"]))
    @db.TransactionDecision::Commit(
      @web.Response::stream(_ => fail("producer must not run")),
    )
  })
  let blocked = try {
    ignore(stream(catalog_transaction_request()))
    false
  } catch {
    @integrations.MysqlTransactionHandlerError::DeferredResponse => true
    e => raise e
  }
  assert_true(blocked)
  let rollback_stream = @integrations.mysql_transaction_handler(pool, (_, conn) => {
    ignore(conn.execute("INSERT INTO shanhai_handler_demo VALUES (?)", ["4"]))
    @db.TransactionDecision::Rollback(
      @web.Response::stream(_ => fail("producer must not run")),
    )
  })
  let blocked_rollback = try {
    ignore(rollback_stream(catalog_transaction_request()))
    false
  } catch {
    @integrations.MysqlTransactionHandlerError::DeferredResponse => true
    e => raise e
  }
  assert_true(blocked_rollback)
  assert_eq(
    pool.run(conn => {
      conn.query("SELECT id FROM shanhai_handler_demo ORDER BY id", [])
    }),
    [[Some("1")]],
  )
  println(
    "integrations live: mysql transaction handler commit/rollback/deferred verified",
  )
}
