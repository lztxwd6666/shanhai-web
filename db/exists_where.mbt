///|
/// Render a bounded existence check for a table using the same validated
/// predicates as Table::count_where. The projection is the constant 1.
pub fn exists_where_sql(
  table : String,
  predicates : Array[Predicate],
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  let r = Render::new(style)
  r.write("SELECT 1 FROM ")
  Select::new(table).where_all(predicates).render_source(r)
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
  let sql = exists_where_sql(self.name, predicates)
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.bind(sql.params)
  stmt.step() is StepResult::Row
}
