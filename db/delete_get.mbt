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
  render_key_delete(table, id_column, id, columns, Shared(style))
}

///|
fn render_key_delete(
  table : String,
  id_column : String,
  id : Value,
  columns : Array[String],
  mode : RenderMode,
) -> Sql raise DbError {
  check_returning_key(id_column, id, columns, mode.placeholder())
  Delete::new(table)
  .where_eq(id_column, id)
  .returning_columns(columns)
  .render_delete(mode)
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
  let columns = self.columns.copy()
  let sql = render_key_delete(
    self.name,
    self.id_column,
    id,
    columns,
    SqliteTable,
  )
  self.read_key_write(conn, { sql, columns, })
}
