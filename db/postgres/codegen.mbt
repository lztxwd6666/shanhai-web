///|
/// A PostgreSQL table or column outside the supported codegen shape.
pub suberror IntrospectionError {
  UnsupportedTable(String)
  UnsupportedColumn(String)
  UnsupportedKey(String)
}

///|
fn pg_text(row : @db.Row, name : String) -> String raise IntrospectionError {
  match row.get(name) {
    Some(@db.Text(value)) => value
    _ => raise UnsupportedColumn(name)
  }
}

///|
/// Generate MoonBit source from one ordinary base table in the current
/// schema. Supported types: integer/bigint/smallint -> Int64,
/// real/double precision -> Double, text/varchar/char -> String, bytea ->
/// Bytes. Unsupported types, generated columns, composite keys, views and
/// tables in other schemas raise explicit errors.
pub async fn render_table_source(
  conn : Conn,
  name : @codegen.RowTypeName,
  table~ : String,
) -> String {
  let tables = conn.query_rows(
    "SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = current_schema() AND table_name = $1",
    [Text(table)],
  )
  guard tables is [entry] &&
    entry.get("table_type") is Some(@db.Text("BASE TABLE")) else {
    raise IntrospectionError::UnsupportedTable(table)
  }
  let key_rows = conn.query_rows(
    "SELECT kcu.column_name FROM information_schema.table_constraints tc JOIN information_schema.key_column_usage kcu ON tc.constraint_schema = kcu.constraint_schema AND tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema AND tc.table_name = kcu.table_name WHERE tc.table_schema = current_schema() AND tc.table_name = $1 AND tc.constraint_type = 'PRIMARY KEY' ORDER BY kcu.ordinal_position",
    [Text(table)],
  )
  guard key_rows is [key_row] else {
    raise IntrospectionError::UnsupportedKey(table)
  }
  let key = pg_text(key_row, "column_name") catch {
    _ => raise IntrospectionError::UnsupportedKey(table)
  }
  let rows = conn.query_rows(
    "SELECT column_name, data_type, is_nullable, is_generated FROM information_schema.columns WHERE table_schema = current_schema() AND table_name = $1 ORDER BY ordinal_position",
    [Text(table)],
  )
  guard !rows.is_empty() else {
    raise IntrospectionError::UnsupportedTable(table)
  }
  let columns : Array[@codegen.ColumnSpec] = []
  let mut key_seen = false
  for row in rows {
    let column = pg_text(row, "column_name")
    let generated = pg_text(row, "is_generated")
    guard generated == "NEVER" else {
      raise IntrospectionError::UnsupportedColumn(column)
    }
    let data_type = pg_text(row, "data_type").to_lower()
    let kind : @codegen.ColumnKind = match data_type {
      "integer" | "bigint" | "smallint" => Integer
      "double precision" | "real" => Real
      "text" | "character varying" | "character" => Text
      "bytea" => Blob
      _ => raise IntrospectionError::UnsupportedColumn(column)
    }
    let nullable = pg_text(row, "is_nullable") == "YES"
    if column == key {
      guard !nullable else { raise IntrospectionError::UnsupportedKey(key) }
      key_seen = true
    }
    columns.push({ name: column, kind, nullable, })
  }
  guard key_seen else { raise IntrospectionError::UnsupportedKey(key) }
  @codegen.render_table_model_source(name, table~, key~, columns[:])
}
