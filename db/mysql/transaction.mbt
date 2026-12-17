///|
/// Run a callback in an explicit transaction and return its value after
/// commit. Callback errors trigger rollback and are propagated unchanged.
/// Use only on a session without a manually started transaction. Do not
/// issue transaction-control SQL or statements that implicitly commit from
/// the callback. Use transactional tables. Nested helper calls are rejected.
pub fn[T] Conn::transaction(self : Conn, body : (Conn) -> T raise) -> T raise {
  guard !self.in_transaction_callback else {
    raise MysqlError::Query("nested_transaction")
  }
  ignore(self.execute("START TRANSACTION", []))
  self.in_transaction_callback = true
  defer {
    self.in_transaction_callback = false
  }
  errdefer self.rollback_transaction()
  let result = body(self)
  ignore(self.execute("COMMIT AND NO CHAIN NO RELEASE", []))
  result
}

///|
fn Conn::rollback_transaction(self : Conn) -> Unit {
  ignore(self.execute("ROLLBACK AND NO CHAIN NO RELEASE", [])) catch {
    _ => self.close()
  }
}
