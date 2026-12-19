///|
/// A MySQL table or column outside the supported codegen shape.
pub suberror IntrospectionError {
  UnsupportedTable(String)
  UnsupportedColumn(String)
  UnsupportedKey(String)
}

///|
fn mysql_text(row : @db.Row, name : String) -> String raise IntrospectionError {
  match row.get(name) {
    Some(@db.Text(value)) => value
    _ => raise UnsupportedColumn(name)
  }
}

///|
/// Generate MoonBit source from one ordinary base table in the current
/// database. Types follow the shared codegen scope: integer family maps to
/// Int64, FLOAT/DOUBLE to Double, string/blob families to String/Bytes.
/// Composite keys, generated columns, non-base tables, and unsupported types
/// (for example DECIMAL, JSON, temporal types) raise an explicit error.
pub fn render_table_source(
  conn : Conn,
  name : @codegen.RowTypeName,
  table~ : String,
) -> String raise {
  let tables = conn.query_rows_typed(
    "SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = ?",
    [@db.Text(table)],
    ["table_name", "table_type"],
    [Text, Text],
  )
  guard tables is [entry] &&
    entry.get("table_type") is Some(@db.Text("BASE TABLE")) else {
    raise IntrospectionError::UnsupportedTable(table)
  }
  let rows = conn.query_rows_typed(
    "SELECT column_name, data_type, is_nullable, column_key, extra FROM information_schema.columns WHERE table_schema = DATABASE() AND table_name = ? ORDER BY ordinal_position",
    [@db.Text(table)],
    ["column_name", "data_type", "is_nullable", "column_key", "extra"],
    [Text, Text, Text, Text, Text],
  )
  guard !rows.is_empty() else {
    raise IntrospectionError::UnsupportedTable(table)
  }
  let keys = rows.filter(row => {
    match row.get("column_key") {
      Some(@db.Text(value)) => value == "PRI"
      _ => false
    }
  })
  guard keys is [key_row] else {
    raise IntrospectionError::UnsupportedKey(table)
  }
  let key = mysql_text(key_row, "column_name") catch {
    _ => raise IntrospectionError::UnsupportedKey(table)
  }
  let columns : Array[@codegen.ColumnSpec] = []
  let mut key_seen = false
  for row in rows {
    let column = mysql_text(row, "column_name")
    let extra = mysql_text(row, "extra")
    guard !extra.contains("GENERATED") &&
      !extra.contains("VIRTUAL") &&
      !extra.contains("STORED") else {
      raise IntrospectionError::UnsupportedColumn(column)
    }
    let data_type = mysql_text(row, "data_type").to_lower()
    let kind : @codegen.ColumnKind = match data_type {
      "int" | "integer" | "bigint" | "smallint" | "mediumint" | "tinyint" =>
        Integer
      "double" | "float" | "real" => Real
      "varchar" | "char" | "text" | "tinytext" | "mediumtext" | "longtext" =>
        Text
      "blob"
      | "tinyblob"
      | "mediumblob"
      | "longblob"
      | "binary"
      | "varbinary" => Blob
      _ => raise IntrospectionError::UnsupportedColumn(column)
    }
    let nullable = mysql_text(row, "is_nullable") == "YES"
    if column == key {
      guard !nullable else { raise IntrospectionError::UnsupportedKey(key) }
      key_seen = true
    }
    columns.push({ name: column, kind, nullable, })
  }
  guard key_seen else { raise IntrospectionError::UnsupportedKey(key) }
  @codegen.render_table_model_source(name, table~, key~, columns[:])
}
