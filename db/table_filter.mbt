///|
/// Page rows matching a grouped filter, in ascending primary-key order.
/// As with `list_where`, offset requires a nonnegative limit.
pub fn[T] Table::list_filter(
  self : Table[T],
  conn : Conn,
  filter : Filter,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise DbError {
  self.list_query(
    conn,
    Select::new(self.name).where_filter(filter),
    limit?,
    offset?,
  )
}

///|
/// Count all rows matching the expression, before pagination.
pub fn[T] Table::count_filter(
  self : Table[T],
  conn : Conn,
  filter : Filter,
) -> Int64 raise DbError {
  count_query(conn, Select::new(self.name).where_filter(filter))
}

///|
/// Update matching rows and return the affected count. Assignments must be
/// declared at construction and the expression cannot contain empty groups.
pub fn[T] Table::update_filter(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
  filter : Filter,
) -> Int64 raise DbError {
  execute_change(conn, self.render_update_where(values, [], filter~))
}

///|
/// Delete matching rows and return the affected count. Empty groups fail.
pub fn[T] Table::delete_filter(
  self : Table[T],
  conn : Conn,
  filter : Filter,
) -> Int64 raise DbError {
  execute_change(
    conn,
    Delete::new(self.name).where_filter(filter).render_delete(SqliteTable),
  )
}
