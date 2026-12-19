///|
/// Page rows matching a grouped filter, in ascending primary-key order.
/// As with `list_where`, offset requires a nonnegative limit.
pub fn[T] Table::list_filter(
  self : Table[T],
  conn : Conn,
  filter : @db.Filter,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise MysqlError {
  self.list_query(
    conn,
    @db.Select::new(self.name).where_filter(filter),
    limit?,
    offset?,
  )
}

///|
/// Count all rows matching the expression, before pagination.
pub fn[T] Table::count_filter(
  self : Table[T],
  conn : Conn,
  filter : @db.Filter,
) -> Int64 raise MysqlError {
  let sql = @db.Select::new(self.name).where_filter(filter).to_count_sql() catch {
      error => raise mysql_builder_error(error)
    }
  count_rows(conn, sql)
}

///|
/// Update matching rows and return the MySQL changed-row count. Assignments
/// must be declared at construction and the expression cannot contain empty
/// groups. Assigning identical values reports zero.
pub fn[T] Table::update_filter(
  self : Table[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  filter : @db.Filter,
) -> Int64 raise MysqlError {
  let sql = self.update_where_sql(values, [], filter~)
  conn.execute_values(sql.text, sql.params)
}

///|
/// Delete matching rows and return the affected count. Empty groups fail.
pub fn[T] Table::delete_filter(
  self : Table[T],
  conn : Conn,
  filter : @db.Filter,
) -> Int64 raise MysqlError {
  let sql = @db.Delete::new(self.name).where_filter(filter).to_sql() catch {
      error => raise mysql_builder_error(error)
    }
  conn.execute_values(sql.text, sql.params)
}
