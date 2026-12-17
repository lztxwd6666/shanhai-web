///|
/// Borrow one PostgreSQL connection for a transaction. Return the loan
/// after commit or rollback, preserving acquisition and callback errors.
pub async fn[T] Pool::transaction(self : Pool, body : async (Conn) -> T) -> T {
  self.run(async fn(conn) { conn.transaction(body) })
}
