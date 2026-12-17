///|
priv suberror MysqlReturnedBusinessError {
  MysqlReturnedBusinessError
}

///|
/// Commit an Ok outcome or roll back an Err before returning it. The
/// connector must acknowledge rollback; if cleanup fails, retire the
/// session and raise Query("transaction_rollback_unconfirmed") instead.
/// Raised callback errors still propagate unchanged. Use transactional
/// tables and no manual transaction control or implicit-commit statements.
pub fn[T, E] Conn::transaction_result(
  self : Conn,
  body : (Conn) -> Result[T, E] raise,
) -> Result[T, E] raise {
  let mut declined : Result[T, E]? = None
  self.transaction(conn => {
    match body(conn) {
      Ok(value) => Ok(value)
      Err(error) => {
        declined = Some(Err(error))
        raise MysqlReturnedBusinessError
      }
    }
  }) catch {
    MysqlReturnedBusinessError if declined is Some(outcome) => {
      guard !self.closed else {
        raise MysqlError::Query("transaction_rollback_unconfirmed")
      }
      outcome
    }
    error => raise error
  }
}

///|
/// Run a typed-outcome transaction on one borrowed connection, returning the
/// loan after commit, rollback, or retirement.
pub fn[T, E] Pool::transaction_result(
  self : Pool,
  body : (Conn) -> Result[T, E] raise,
) -> Result[T, E] raise {
  self.run(conn => conn.transaction_result(body))
}
