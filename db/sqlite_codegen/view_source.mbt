///|
/// Generate a read-only row and decoder for one ordinary main-schema view.
/// Recognized SQLite scalar types are kept; all view columns are nullable
/// because catalog metadata does not establish projection nullability.
/// This does not infer expression types, create a table factory, or read rows.
/// Unlike generated tables, view consumers use the shared, bare-name query
/// builder. Reject labels that would select a literal instead of the column.
pub fn render_view_source(
  conn : @db.Conn,
  name : @codegen.RowTypeName,
  view~ : String,
) -> String raise {
  guard @db.column_name_error(view) is None && view == view.to_lower() else {
    raise IntrospectionError::UnsupportedTable(view)
  }
  let objects = catalog(
    conn, "SELECT name, type FROM pragma_table_list(?) WHERE schema = 'main'", view,
  )
  guard objects is [object] &&
    @db.row_text(object, "type") == Some("view") &&
    @db.row_text(object, "name") == Some(view) else {
    raise IntrospectionError::UnsupportedTable(view)
  }
  let rows = catalog(
    conn, "SELECT name, type, \"notnull\", pk, hidden FROM pragma_table_xinfo(?, 'main') ORDER BY cid",
    view,
  )
  guard !rows.is_empty() else {
    raise IntrospectionError::UnsupportedTable(view)
  }
  let columns = []
  for row in rows {
    let column = column_spec(row, "", false)
    guard @db.row_int(row, "hidden") == Some(0L) &&
      @db.column_name_error(column.name) is None else {
      raise IntrospectionError::UnsupportedColumn(column.name)
    }
    // These expressions prepare successfully while selecting an SQL literal.
    // Unlike clock/NULL tokens, TRUE and FALSE resolve to existing columns.
    if column.name
      is ("null" | "current_date" | "current_time" | "current_timestamp") {
      raise IntrospectionError::UnsupportedColumn(column.name)
    }
    columns.push({ ..column, nullable: true, })
  }
  let source = @codegen.render_row_model_source(name, columns[:])
  let sql = @db.Select::new("main." + view)
    .columns(columns.map(column => column.name))
    .to_sql()
  check_projection(conn, view, sql.text)
  source
}
