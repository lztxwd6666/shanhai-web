///|
/// An explicit transaction decision and the value to return after completion.
pub(all) enum TransactionDecision[T] {
  Commit(T)
  Rollback(T)
}

///|
/// Borrow one SQLite connection for a top-level transaction. The callback
/// chooses commit or rollback; either returns its value only after SQLite
/// accepts the respective statement. Raised errors keep the same semantics
/// as Pool::transaction. Do not retain the loan or issue transaction-control
/// statements in the callback. A connection with unfinished work is cleaned
/// up or retired by the pool rather than returned as idle.
pub fn[T] Pool::transaction_decide(
  self : Pool,
  body : (Conn) -> TransactionDecision[T] raise,
) -> T raise {
  self.run(conn => conn.transaction_top_level(body))
}

///|
fn[T] Conn::transaction_top_level(
  self : Conn,
  body : (Conn) -> TransactionDecision[T] raise,
) -> T raise {
  self.exec("BEGIN IMMEDIATE")
  errdefer rollback(self)
  match self.run_transaction_body(body) {
    Commit(value) => {
      self.exec("COMMIT")
      value
    }
    Rollback(value) => {
      self.exec("ROLLBACK")
      value
    }
  }
}
