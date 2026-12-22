///|
/// A SQLite table or column outside the supported model shape.
pub suberror IntrospectionError {
  UnsupportedTable(String)
  UnsupportedColumn(String)
  UnsupportedKey(String)
}

///|
fn catalog(
  conn : @db.Conn,
  sql : String,
  table : String,
) -> Array[@db.Row] raise @db.DbError {
  let stmt = conn.prepare(sql)
  defer stmt.finalize()
  stmt.all([@db.Text(table)])
}

///|
/// Generate MoonBit source from one ordinary STRICT main-schema table.
/// STORED and VIRTUAL generated columns are read-only projections. Reject
/// other hidden columns, unsupported scalar declarations, non-single-column
/// keys, and projections that require quoted names. Call on a stable schema;
/// discovery and the generated factory target main, ignoring other schemas.
pub fn render_table_source(
  conn : @db.Conn,
  name : @codegen.RowTypeName,
  table~ : String,
) -> String raise {
  let tables = catalog(
    conn, "SELECT schema, type, strict FROM pragma_table_list(?) WHERE schema = 'main'",
    table,
  )
  guard tables is [entry] &&
    @db.row_text(entry, "schema") == Some("main") &&
    @db.row_text(entry, "type") == Some("table") &&
    @db.row_int(entry, "strict") == Some(1L) else {
    raise UnsupportedTable(table)
  }
  let rows = catalog(
    conn, "SELECT name, type, \"notnull\", pk, hidden FROM pragma_table_xinfo(?, 'main') ORDER BY cid",
    table,
  )
  let keys = rows.filter(row => @db.row_int(row, "pk").unwrap_or(0L) > 0L)
  guard keys is [key_row] && @db.row_text(key_row, "name") is Some(key) else {
    raise UnsupportedKey(table)
  }
  let key_is_alias = @db.row_text(key_row, "type") == Some("INTEGER") &&
    catalog(
      conn, "SELECT origin FROM pragma_index_list(?, 'main') WHERE origin = 'pk'",
      table,
    ).is_empty()
  let columns = rows.map(row => column_spec(row, key, key_is_alias))
  let qualified = "main." + table
  let source = render_model(name, qualified, key, columns, rows)
  let sql = @db.Select::new(qualified)
    .columns(columns.map(column => column.name))
    .where_eq(key, @db.Integer(0L))
    .limit(1)
    .to_sql()
  // Use the same read shape as the generated table; prepare without stepping.
  let statement = conn.prepare(sql.text) catch {
    @db.DbError::Prepare(_) => raise UnsupportedTable(table)
    @db.DbError::_ as error => raise error
  }
  statement.finalize()
  source
}

///|
fn render_model(
  name : @codegen.RowTypeName,
  table : String,
  key : String,
  columns : Array[@codegen.ColumnSpec],
  rows : Array[@db.Row],
) -> String raise {
  let writable = []
  for i, row in rows {
    if @db.row_int(row, "hidden") == Some(0L) {
      writable.push(columns[i].name)
    }
  }
  if writable.length() == columns.length() {
    @codegen.render_table_model_source(name, table~, key~, columns[:])
  } else {
    @codegen.render_table_model_source_with_writable_columns(
      name,
      table~,
      key~,
      columns[:],
      writable=writable[:],
    )
  }
}

///|
fn column_spec(
  row : @db.Row,
  key : String,
  key_is_alias : Bool,
) -> @codegen.ColumnSpec raise IntrospectionError {
  let name = @db.row_text(row, "name").unwrap_or("")
  let hidden = @db.row_int(row, "hidden")
  // SQLite table_xinfo marks VIRTUAL and STORED generated columns 2 and 3.
  let generated = hidden == Some(2L) || hidden == Some(3L)
  guard hidden == Some(0L) || (generated && name != key) else {
    raise UnsupportedColumn(name)
  }
  let kind : @codegen.ColumnKind = match @db.row_text(row, "type") {
    Some("INTEGER") | Some("INT") => Integer
    Some("REAL") => Real
    Some("TEXT") => Text
    Some("BLOB") => Blob
    _ => raise UnsupportedColumn(name)
  }
  let nullable = @db.row_int(row, "notnull") != Some(1L) &&
    !(name == key && key_is_alias)
  guard name != key || !nullable else { raise UnsupportedKey(key) }
  { name, kind, nullable, }
}
