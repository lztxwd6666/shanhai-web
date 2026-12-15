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
  exists_query(conn, sql)
}

///|
/// Report whether any row matches a grouped filter, without ordering or
/// decoding rows. Empty groups are invalid, including under NOT.
pub async fn[T] PgTable::exists_filter(
  self : PgTable[T],
  conn : Conn,
  filter : @db.Filter,
) -> Bool raise PgError {
  let sql = @db.exists_filter_sql(self.name, filter, style=@db.Dollar) catch {
    e => raise Invalid(e.to_string())
  }
  exists_query(conn, sql)
}

///|
async fn exists_query(conn : Conn, sql : @db.Sql) -> Bool raise PgError {
  // SELECT's command tag contains the number of rows returned (0 or 1).
  conn.execute_params(sql.text, params_of(sql.params)) == 1
}
