///|
/// Borrow one MySQL connection for a transaction. Return the loan after
/// commit or rollback. The callback must use transactional tables and
/// avoid transaction-control and implicit-commit statements.
pub fn[T] Pool::transaction(self : Pool, body : (Conn) -> T raise) -> T raise {
  self.run(conn => conn.transaction(body))
}
