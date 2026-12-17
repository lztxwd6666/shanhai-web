///|
/// The MySQL transaction handler requires a fully buffered response.
pub suberror MysqlTransactionHandlerError {
  DeferredResponse
}

///|
/// Adapt a synchronous MySQL callback into a transaction-scoped handler.
/// Commit and rollback are explicit, independent of HTTP status; the
/// response is returned only after the database confirms the requested action.
/// Do not retain the loan, use transaction-control or implicit-commit SQL,
/// or rely on rollback for nontransactional tables. Streaming and upgrades
/// are rejected. Connector calls still block the calling thread.
pub fn mysql_transaction_handler(
  pool : @mysql.Pool,
  handle : (@web.Request, @mysql.Conn) -> @db.TransactionDecision[@web.Response] raise,
) -> @web.Handler {
  request => {
    let outcome = pool.transaction_result(conn => {
      let (response, commit) = match handle(request, conn) {
        @db.TransactionDecision::Commit(response) => (response, true)
        @db.TransactionDecision::Rollback(response) => (response, false)
      }
      guard !has_deferred_response(response) else {
        raise MysqlTransactionHandlerError::DeferredResponse
      }
      if commit {
        Ok(response)
      } else {
        Err(response)
      }
    })
    match outcome {
      Ok(response) | Err(response) => response
    }
  }
}
