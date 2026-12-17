///|
priv suberror RollbackReturnedResult {
  RollbackReturnedResult
}

///|
/// Borrow one connection, committing a callback's Ok or rolling back its Err.
/// Return the original typed business result; raised database or application
/// errors still propagate. A cleanup failure retires the connection rather
/// than making it available to another borrower.
pub async fn[T, E] Pool::transaction_result(
  self : Pool,
  body : async (Conn) -> Result[T, E],
) -> Result[T, E] {
  let mut rejected : Result[T, E]? = None
  self.transaction(async fn(conn) {
    match body(conn) {
      Ok(value) => Ok(value)
      Err(error) => {
        rejected = Some(Err(error))
        raise RollbackReturnedResult
      }
    }
  }) catch {
    RollbackReturnedResult if rejected is Some(outcome) => outcome
    e => raise e
  }
}
