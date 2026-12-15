///|
/// Render a key-guarded DELETE with a nonempty RETURNING projection.
/// The key must be explicit, non-NULL and not NaN. Dollar rendering
/// limits the key column to 63 ASCII bytes. Use delete_get to check and
/// decode a single result.
pub fn Delete::key_returning_sql(
  table : String,
  id_column : String,
  id : Value,
  columns : Array[String],
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  check_returning_key(id_column, id, columns, style)
  Delete::new(table)
  .where_eq(id_column, id)
  .returning_columns(columns)
  .to_sql(style~)
}

///|
/// Delete by the declared key and decode the removed row (SQLite 3.35+).
/// No returned row gives None. Multiple rows or a decoder rejection roll
/// back the write. Inside a transaction this uses a savepoint.
pub fn[T] Table::delete_get(
  self : Table[T],
  conn : Conn,
  id : Value,
) -> T? raise DbError {
  let sql = Delete::key_returning_sql(
    self.name,
    self.id_column,
    id,
    self.columns,
  )
  self.read_key_write(conn, sql)
}
