///|
/// The transaction handler can only return fully buffered responses.
pub suberror PostgresTransactionHandlerError {
  DeferredResponse
}

///|
/// Adapt an asynchronous request callback to a checked PostgreSQL pool
/// transaction. The callback explicitly commits or rolls back, independently
/// of the response status. A business rollback response is returned only
/// after the pool confirms transaction cleanup.
///
/// Do not retain the loan or issue transaction-control statements. Streaming
/// and upgraded responses are rejected. The loan is not stored in the request.
pub fn postgres_transaction_handler(
  pool : @postgres.Pool,
  handle : async (@web.Request, @postgres.Conn) -> @db.TransactionDecision[
    @web.Response,
  ],
) -> @web.Handler {
  postgres_transaction_handler_with(
    callback => pool.transaction_result(callback),
    handle,
  )
}

///|
fn[C] postgres_transaction_handler_with(
  run : async (async (C) -> Result[@web.Response, @web.Response]) -> Result[
    @web.Response,
    @web.Response,
  ],
  handle : async (@web.Request, C) -> @db.TransactionDecision[@web.Response],
) -> @web.Handler {
  request => {
    let result = run(conn => {
      match handle(request, conn) {
        @db.TransactionDecision::Commit(response) => {
          guard !has_deferred_response(response) else {
            raise PostgresTransactionHandlerError::DeferredResponse
          }
          Ok(response)
        }
        @db.TransactionDecision::Rollback(response) => {
          guard !has_deferred_response(response) else {
            raise PostgresTransactionHandlerError::DeferredResponse
          }
          Err(response)
        }
      }
    })
    match result {
      Ok(response) | Err(response) => response
    }
  }
}
