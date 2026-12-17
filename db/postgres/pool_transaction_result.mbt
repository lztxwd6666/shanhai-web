///|
priv suberror RollbackReturnedResult {
  RollbackReturnedResult
}

///|
/// Borrow one connection, committing a callback's Ok or rolling back its Err.
/// A typed Err is returned only after rollback reaches an idle session. If
/// cleanup cannot be confirmed, retire the session and raise
/// PgError::Io("transaction_rollback_unconfirmed"). Raised callback errors
/// still propagate unchanged. The callback must not end the transaction itself.
pub async fn[T, E] Pool::transaction_result(
  self : Pool,
  body : async (Conn) -> Result[T, E],
) -> Result[T, E] {
  self.run(async fn(conn) {
    let mut rejected : Result[T, E]? = None
    conn.transaction(async fn(tx) {
      match body(tx) {
        Ok(value) => Ok(value)
        Err(error) => {
          guard tx.closed || tx.status != b'I' else {
            raise PgError::Invalid("transaction ended inside its callback")
          }
          rejected = Some(Err(error))
          raise RollbackReturnedResult
        }
      }
    }) catch {
      RollbackReturnedResult if rejected is Some(outcome) => {
        guard !conn.closed && conn.status == b'I' else {
          conn.close()
          raise PgError::Io("transaction_rollback_unconfirmed")
        }
        outcome
      }
      e => raise e
    }
  })
}
