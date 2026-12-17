///|
/// Borrow one PostgreSQL connection for a transaction. Return the loan
/// after commit or rollback, preserving acquisition and callback errors.
pub async fn[T] Pool::transaction(self : Pool, body : async (Conn) -> T) -> T {
  self.run(async fn(conn) { conn.transaction(body) })
}

///|
/// Borrow one connection for a read-only Repeatable Read report snapshot.
/// Release the loan after commit or rollback, even if the report raises.
/// Do not retain the borrowed connection beyond the callback.
pub async fn[T] Pool::read_snapshot(self : Pool, body : async (Conn) -> T) -> T {
  self.run(async fn(conn) { conn.read_snapshot(body) })
}
