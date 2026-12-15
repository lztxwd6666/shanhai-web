///|
/// Report whether any row matches all predicates. An empty list tests
/// whether the table is nonempty. Does not order or decode rows.
pub async fn[T] PgTable::exists_where(
  self : PgTable[T],
  conn : Conn,
  predicates : Array[@db.Predicate],
) -> Bool raise PgError {
  let sql = @db.exists_where_sql(self.name, predicates, style=@db.Dollar) catch {
    e => raise Invalid(e.to_string())
  }
  // SELECT's command tag contains the number of rows returned (0 or 1).
  conn.execute_params(sql.text, params_of(sql.params)) == 1
}
