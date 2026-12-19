///|
fn catalog_transaction_request() -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/catalog",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
fn catalog_editions(pool : @db.Pool) -> Array[@db.Value?] raise {
  pool.run(conn => {
    let stmt = conn.prepare("SELECT edition FROM catalog ORDER BY edition")
    defer stmt.finalize()
    stmt.all([]).map(row => row.at(0))
  })
}

///|
async test "SQLite request callback decides transaction independently of status" {
  let pool = @db.Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  pool.run(conn => conn.exec("CREATE TABLE catalog (edition INTEGER)"))
  let commit = @integrations.sqlite_transaction_handler(pool, (request, conn) => {
    assert_eq(request.path(), "/catalog")
    conn.exec("INSERT INTO catalog VALUES (1)")
    @db.TransactionDecision::Commit(@web.Response::new(200))
  })
  let rollback = @integrations.sqlite_transaction_handler(pool, (_, conn) => {
    conn.exec("INSERT INTO catalog VALUES (2)")
    @db.TransactionDecision::Rollback(@web.Response::new(200))
  })
  assert_eq(commit(catalog_transaction_request()).inner().status().code, 200)
  assert_eq(rollback(catalog_transaction_request()).inner().status().code, 200)
  assert_eq(catalog_editions(pool), [Some(@db.Integer(1L))])
  assert_eq(pool.idle_count(), 1)
}

///|
async test "SQLite request callback refuses deferred responses without committing" {
  let pool = @db.Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  pool.run(conn => conn.exec("CREATE TABLE catalog (edition INTEGER)"))
  let deferred = [
    @web.Response::stream(_ => fail("producer must not run")),
    @web.Response::new(200).upgrade((_, _) => fail("upgrade must not run")),
  ]
  for commit in [true, false] {
    for response in deferred {
      let handler = @integrations.sqlite_transaction_handler(pool, (_, conn) => {
        conn.exec("INSERT INTO catalog VALUES (1)")
        if commit {
          @db.TransactionDecision::Commit(response)
        } else {
          @db.TransactionDecision::Rollback(response)
        }
      })
      let rejected = try handler(catalog_transaction_request()) catch {
        @integrations.SqliteTransactionHandlerError::DeferredResponse => true
        error => raise error
      } noraise {
        _ => false
      }
      assert_true(rejected)
    }
  }
  assert_eq(catalog_editions(pool), [])
  assert_eq(pool.idle_count(), 1)
}
