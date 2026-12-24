///|
/// Insert one row and decode its RETURNING result before committing
/// (SQLite 3.35+). A missing or undecodable result rolls back the write.
/// Uses INSERT OR ABORT and a savepoint inside an existing transaction.
pub fn[T] Table::insert_get_atomic(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
) -> T raise DbError {
  let projected = self.render_insert_get(values, sqlite_abort=true)
  guard self.read_key_write(
      conn,
      projected,
      missing_row="insert returned no row",
    )
    is Some(value) else {
    raise DbError::Decode("insert returned no row")
  }
  value
}
