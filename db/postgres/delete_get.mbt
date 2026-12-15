///|
/// Delete by the declared key and decode the removed row.
/// Multiple rows or a decoder rejection roll back the write. No returned
/// row gives None; inside a transaction this uses a savepoint.
pub async fn[T] PgTable::delete_get(
  self : PgTable[T],
  conn : Conn,
  id : @db.Value,
) -> T? raise PgError {
  let sql = @db.Delete::key_returning_sql(
    self.name,
    self.id_column,
    id,
    self.columns,
    style=@db.Dollar,
  ) catch {
    e => raise Invalid(e.to_string())
  }
  self.read_key_write(conn, sql)
}
