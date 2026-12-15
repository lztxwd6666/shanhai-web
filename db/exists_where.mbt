///|
/// Render a bounded existence check for a table using the same validated
/// predicates as Table::count_where. The projection is the constant 1.
pub fn exists_where_sql(
  table : String,
  predicates : Array[Predicate],
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  render_exists(Select::new(table).where_all(predicates), style)
}

///|
/// Render a bounded existence check using the same grouped expression
/// as Table::count_filter. Empty groups are invalid.
pub fn exists_filter_sql(
  table : String,
  filter : Filter,
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  render_exists(Select::new(table).where_filter(filter), style)
}

///|
fn render_exists(query : Select, style : Placeholder) -> Sql raise DbError {
  let r = Render::new(style)
  r.write("SELECT 1 FROM ")
  query.render_source(r)
  r.write(" LIMIT 1")
  r.finish()
}

///|
/// Report whether any row matches all predicates. An empty list tests
/// whether the table is nonempty. Does not order or decode rows.
pub fn[T] Table::exists_where(
  self : Table[T],
  conn : Conn,
  predicates : Array[Predicate],
) -> Bool raise DbError {
  exists_query(conn, exists_where_sql(self.name, predicates))
}

///|
/// Report whether any row matches a grouped filter, without ordering or
/// decoding rows. Empty groups are invalid, including under NOT.
pub fn[T] Table::exists_filter(
  self : Table[T],
  conn : Conn,
  filter : Filter,
) -> Bool raise DbError {
  exists_query(conn, exists_filter_sql(self.name, filter))
}

///|
fn exists_query(conn : Conn, sql : Sql) -> Bool raise DbError {
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.bind(sql.params)
  stmt.step() is StepResult::Row
}
