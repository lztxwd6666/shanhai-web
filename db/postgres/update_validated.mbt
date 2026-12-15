///|
/// Check just the SET fields of a guarded update. Return Err(violations)
/// without I/O, or Ok(the affected count), which can be zero.
/// Structural and database errors still raise PgError.
pub async fn[T] PgTable::update_where_validated(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  predicates : Array[@db.Predicate],
  validate~ : (@db.Row) -> Array[@validation.Violation],
) -> Result[Int32, Array[@validation.Violation]] raise PgError {
  // Freeze SET and WHERE before the callback can edit the source arrays.
  self.check_assignments(values)
  let sql = update_where_sql(self.name, values, predicates)
  let row = @db.Row::new(
    values.map(entry => entry.0),
    values.map(entry => entry.1),
  )
  let errors = validate(row)
  if !errors.is_empty() {
    return Err(errors)
  }
  Ok(conn.execute_params(sql.text, params_of(sql.params)))
}
