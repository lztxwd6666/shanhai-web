///|
/// A RETURNING statement and the explicit projection captured during render.
priv struct ProjectedSql {
  sql : Sql
  columns : Array[String]
}

///|
/// With both column naming PRAGMAs off, SQLite may return the exact SQL
/// expression text, including brackets introduced by our renderer. Restore
/// only those generated labels, at their original projection positions.
/// Preserve schema spelling, qualified metadata and wildcard results; raw
/// Statement results never go through this function.
/// The row has just been read and its name array is still owned by the caller.
fn sqlite_projection_row(row : Row, columns : Array[String]) -> Row {
  if row.length() != columns.length() {
    return row
  }
  for i, name in columns {
    if row.names[i].has_prefix("[") {
      let out = @buffer.Buffer()
      write_sqlite_name(out, name)
      if row.names[i] == @utf8.decode_lossy(out.to_bytes()) {
        row.names[i] = name
      }
    }
  }
  row
}
