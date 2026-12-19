///|
fn pg_transaction_fixture() -> @web.Request {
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
async test "PostgreSQL handler preserves explicit decisions with the same status" {
  let actions = []
  let runner : async (async (Unit) -> Result[@web.Response, @web.Response]) -> Result[
    @web.Response,
    @web.Response,
  ] = callback => {
    let result = callback(())
    actions.push(if result is Ok(_) { "commit" } else { "rollback" })
    result
  }
  let commit = postgres_transaction_handler_with(runner, (_, _) => {
    @db.TransactionDecision::Commit(@web.Response::new(200))
  })
  let rollback = postgres_transaction_handler_with(runner, (_, _) => {
    @db.TransactionDecision::Rollback(@web.Response::new(200))
  })
  assert_eq(commit(pg_transaction_fixture()).inner().status().code, 200)
  assert_eq(rollback(pg_transaction_fixture()).inner().status().code, 200)
  assert_eq(actions, ["commit", "rollback"])
}

///|
async test "PostgreSQL handler does not return a response after unconfirmed cleanup" {
  let handler = postgres_transaction_handler_with(
    callback => {
      assert_true(callback(()) is Err(_))
      raise Failure("rollback not confirmed")
    },
    (_, _) => @db.TransactionDecision::Rollback(@web.Response::new(200)),
  )
  let rejected = try handler(pg_transaction_fixture()) catch {
    Failure("rollback not confirmed") => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(rejected)
}

///|
async test "PostgreSQL handler rejects deferred response before transaction decision returns" {
  let handler = postgres_transaction_handler_with(
    callback => {
      ignore(callback(()))
      fail("no decision should be returned")
    },
    (_, _) => {
      @db.TransactionDecision::Commit(
        @web.Response::stream(_ => fail("not invoked")),
      )
    },
  )
  let rejected = try handler(pg_transaction_fixture()) catch {
    PostgresTransactionHandlerError::DeferredResponse => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(rejected)
}

///|
async test "PostgreSQL handler rejects a deferred rollback response before cleanup returns" {
  let handler = postgres_transaction_handler_with(
    callback => {
      ignore(callback(()))
      fail("no decision should be returned")
    },
    (_, _) => {
      @db.TransactionDecision::Rollback(
        @web.Response::stream(_ => fail("not invoked")),
      )
    },
  )
  let rejected = try handler(pg_transaction_fixture()) catch {
    PostgresTransactionHandlerError::DeferredResponse => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(rejected)
}
