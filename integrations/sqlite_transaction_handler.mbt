///|
/// The transaction handler can only return fully buffered responses.
pub suberror SqliteTransactionHandlerError {
  DeferredResponse
}

///|
/// Adapt a synchronous SQLite callback into a transaction-scoped handler.
/// The caller explicitly commits or rolls back; response status is ignored.
/// The response is returned only after the selected action succeeds.
///
/// Do not retain the borrowed connection or issue transaction-control
/// statements. Streaming and upgraded responses are rejected before commit.
/// This does not attach the loan to request extensions, wrap other layers,
/// or make the callback asynchronous.
pub fn sqlite_transaction_handler(
  pool : @db.Pool,
  handle : (@web.Request, @db.Conn) -> @db.TransactionDecision[@web.Response] raise,
) -> @web.Handler {
  request => {
    pool.transaction_decide(conn => {
      match handle(request, conn) {
        @db.TransactionDecision::Commit(response) =>
          @db.TransactionDecision::Commit(require_buffered_response(response))
        @db.TransactionDecision::Rollback(response) =>
          @db.TransactionDecision::Rollback(require_buffered_response(response))
      }
    })
  }
}

///|
fn require_buffered_response(
  response : @web.Response,
) -> @web.Response raise SqliteTransactionHandlerError {
  guard !has_deferred_response(response) else {
    raise SqliteTransactionHandlerError::DeferredResponse
  }
  response
}

///|
fn has_deferred_response(response : @web.Response) -> Bool {
  response.is_streaming() || response.take_upgrade() is Some(_)
}
