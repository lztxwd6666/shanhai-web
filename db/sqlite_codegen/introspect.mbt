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
/// These labels belong to our metadata decoder, not the caller's result naming mode.
fn catalog_columns(
  conn : @db.Conn,
  relation : String,
) -> Array[@db.Row] raise @db.DbError {
  catalog(
    conn,
    "SELECT name AS name, type AS type, [notnull] AS required, pk AS pk, hidden AS hidden " +
    "FROM pragma_table_xinfo(?, 'main') ORDER BY cid",
    relation,
  )
}

///|
/// Generate MoonBit source from one ordinary STRICT main-schema table.
/// STORED and VIRTUAL generated columns are read-only projections. Reject
/// other hidden columns, unsupported scalar declarations, and names outside
/// the lowercase ASCII model contract. SQLite typed tables quote accepted
/// names. STRICT WITHOUT ROWID tables may have two ordinary integer primary keys. Generated non-key projections
/// are read-only on either shape. Call on a stable schema;
/// discovery and the generated factory target main, ignoring other schemas.
pub fn render_table_source(
  conn : @db.Conn,
  name : @codegen.RowTypeName,
  table~ : String,
) -> String raise {
  let tables = catalog(
    conn, "SELECT name AS name, wr AS wr FROM pragma_table_list(?) WHERE schema = 'main' AND type = 'table' AND strict = 1",
    table,
  )
  guard tables is [entry] && @db.row_text(entry, "name") is Some(declared) else {
    raise UnsupportedTable(table)
  }
  // SQLite accepts a case alias. Pass a mixed-case catalog name to the
  // shared renderer unchanged so it reports InvalidTable. For a lowercase
  // catalog name, retain the caller's spelling and its existing validation.
  let table = if declared == declared.to_lower() { table } else { declared }
  let rows = catalog_columns(conn, table)
  let keys = rows.filter(row => @db.row_int(row, "pk").unwrap_or(0L) > 0L)
  if keys.length() == 2 && @db.row_int(entry, "wr") == Some(1L) {
    return render_pair(conn, name, table, rows, keys)
  }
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
  check_table_projection(conn, table)
  source
}

///|
fn check_table_projection(conn : @db.Conn, table : String) -> Unit raise {
  // Only called after the model renderer has validated every name. All
  // inspected table columns are projected by *, including generated columns.
  // The typed table itself quotes names; the shared Select builder does not.
  check_projection(conn, table, "SELECT * FROM [main].[\{table}] LIMIT 0")
}

///|
fn check_projection(
  conn : @db.Conn,
  table : String,
  sql : String,
) -> Unit raise {
  let statement = conn.prepare(sql) catch {
    @db.DbError::Prepare(_) => raise UnsupportedTable(table)
    @db.DbError::_ as error => raise error
  }
  statement.finalize()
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
  let nullable = @db.row_int(row, "required") != Some(1L) &&
    !(name == key && key_is_alias)
  guard name != key || !nullable else { raise UnsupportedKey(key) }
  { name, kind, nullable, }
}

///|
fn render_pair(
  conn : @db.Conn,
  name : @codegen.RowTypeName,
  table : String,
  rows : Array[@db.Row],
  keys : Array[@db.Row],
) -> String raise {
  let rank_one = keys.filter(row => @db.row_int(row, "pk") == Some(1L))
  let rank_two = keys.filter(row => @db.row_int(row, "pk") == Some(2L))
  guard rank_one is [one] &&
    rank_two is [two] &&
    @db.row_text(one, "name") is Some(first_key) &&
    @db.row_text(two, "name") is Some(second_key) else {
    raise UnsupportedKey(table)
  }
  let qualified = "main." + table
  let columns = rows.map(row => column_spec(row, first_key, false))
  let source = render_pair_model(
    name, qualified, first_key, second_key, columns, rows,
  )
  check_table_projection(conn, table)
  source
}

///|
fn render_pair_model(
  name : @codegen.RowTypeName,
  table : String,
  first_key : String,
  second_key : String,
  columns : Array[@codegen.ColumnSpec],
  rows : Array[@db.Row],
) -> String raise {
  if rows.all(row => @db.row_int(row, "hidden") == Some(0L)) {
    return @codegen.render_int64_pair_model_source(
      name,
      table~,
      first_key~,
      second_key~,
      columns[:],
    )
  }
  let writable = []
  for i, row in rows {
    let column = columns[i].name
    if column != first_key &&
      column != second_key &&
      @db.row_int(row, "hidden") == Some(0L) {
      writable.push(column)
    }
  }
  @codegen.render_int64_pair_model_source_with_writable_columns(
    name,
    table~,
    first_key~,
    second_key~,
    columns[:],
    writable=writable[:],
  )
}
