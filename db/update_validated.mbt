///|
/// Check just the SET fields of a guarded update. Return Err(violations)
/// without I/O, or Ok(the affected count), which can be zero.
/// Structural and database errors still raise DbError.
pub fn[T] Table::update_where_validated(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
  predicates : Array[Predicate],
  validate~ : (Row) -> Array[@validation.Violation],
) -> Result[Int64, Array[@validation.Violation]] raise DbError {
  // Freeze SET and WHERE before the callback can edit the source arrays.
  let sql = self.render_update_where(values, predicates)
  let row = Row::new(values.map(entry => entry.0), values.map(entry => entry.1))
  let errors = validate(row)
  if !errors.is_empty() {
    return Err(errors)
  }
  Ok(execute_change(conn, sql))
}
