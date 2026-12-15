///|
/// Insert one row and decode its RETURNING result before committing.
/// A missing or undecodable result rolls back the write. Inside a caller
/// transaction, the insert uses a savepoint and the caller owns the commit.
pub async fn[T] PgTable::insert_get_atomic(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
) -> T raise PgError {
  let sql = self.render_insert_get(values)
  guard self.read_key_write(conn, sql, missing_row="insert returned no row")
    is Some(value) else {
    raise Decode("insert returned no row")
  }
  value
}
