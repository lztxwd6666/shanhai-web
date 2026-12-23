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
  validate_update(
    conn,
    values,
    self.render_update_where(values, predicates),
    validate,
  )
}

///|
/// Validate only SET assignments, and update rows matching a grouped filter.
/// Structural validation and SQL rendering happen before the validator;
/// violations return Err with no database I/O.
pub fn[T] Table::update_filter_validated(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
  filter : Filter,
  validate~ : (Row) -> Array[@validation.Violation],
) -> Result[Int64, Array[@validation.Violation]] raise DbError {
  validate_update(
    conn,
    values,
    self.render_update_where(values, [], filter~),
    validate,
  )
}

///|
fn validate_update(
  conn : Conn,
  values : Array[(String, Value)],
  sql : Sql,
  validate : (Row) -> Array[@validation.Violation],
) -> Result[Int64, Array[@validation.Violation]] raise DbError {
  let row = Row::new(values.map(entry => entry.0), values.map(entry => entry.1))
  let errors = validate(row)
  if !errors.is_empty() {
    return Err(errors)
  }
  Ok(execute_change(conn, sql))
}
