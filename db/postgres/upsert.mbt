///|
/// Insert by the declared id_column or apply the explicit conflict action.
/// Return the affected count, not a generated key. Requires PostgreSQL 9.5+.
pub async fn[T] PgTable::upsert(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  action~ : @db.OnConflict,
) -> Int32 raise PgError {
  self.check_assignments(values)
  let sql = @db.Insert::upsert_sql(
    self.name,
    values,
    id_column=self.id_column,
    action~,
    style=@db.Dollar,
  ) catch {
    e => raise Invalid(e.to_string())
  }
  conn.execute_params(sql.text, params_of(sql.params))
}
