///|
/// Page rows matching a grouped filter, in ascending primary-key order.
/// As with `list_where`, offset requires a nonnegative limit.
pub async fn[T] PgTable::list_filter(
  self : PgTable[T],
  conn : Conn,
  filter : @db.Filter,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise PgError {
  self.list_query(
    conn,
    @db.Select::new(self.name).where_filter(filter),
    limit?,
    offset?,
  )
}

///|
/// Count all rows matching the expression, before pagination.
pub async fn[T] PgTable::count_filter(
  self : PgTable[T],
  conn : Conn,
  filter : @db.Filter,
) -> Int64 raise PgError {
  count_query(conn, @db.Select::new(self.name).where_filter(filter))
}

///|
/// Update matching rows and return the affected count. Assignments must be
/// declared at construction and the expression cannot contain empty groups.
pub async fn[T] PgTable::update_filter(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  filter : @db.Filter,
) -> Int32 raise PgError {
  self.check_assignments(values)
  let sql = update_where_sql(self.name, values, [], filter~)
  conn.execute_params(sql.text, params_of(sql.params))
}

///|
/// Delete matching rows and return the affected count. Empty groups fail.
pub async fn[T] PgTable::delete_filter(
  self : PgTable[T],
  conn : Conn,
  filter : @db.Filter,
) -> Int32 raise PgError {
  let sql = delete_where_sql(self.name, [], filter~)
  conn.execute_params(sql.text, params_of(sql.params))
}
