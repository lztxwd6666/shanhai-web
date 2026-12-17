///|
/// Borrow one SQLite connection for a transaction. Return the loan after
/// commit or rollback, preserving acquisition and callback errors.
pub fn[T] Pool::transaction(self : Pool, body : (Conn) -> T raise) -> T raise {
  self.run(conn => conn.transaction(body))
}
