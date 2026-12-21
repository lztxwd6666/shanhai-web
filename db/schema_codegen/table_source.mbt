///|
/// A model declaration that cannot form a typed table.
pub suberror TableModelError {
  InvalidTable(String)
  InvalidTableColumn(String)
  InvalidKey(String)
}

///|
/// Preview a row model and a table_schema factory sharing its columns and
/// decoder. Each name segment must be a lowercase ASCII identifier. A table
/// may include one schema qualifier; column names must be bare.
/// The key must be a declared nonnullable column. No database is inspected
/// and no uniqueness or schema constraints are inferred.
pub fn render_table_model_source(
  name : RowTypeName,
  table~ : String,
  key~ : String,
  columns : ArrayView[ColumnSpec],
) -> String raise {
  render_table_model(name, table, key, columns, "")
}

///|
/// Like `render_table_model_source`, with an explicit writable subset.
/// The decoder still sees the full projection; the generated table factory
/// rejects writes to columns outside the subset.
pub fn render_table_model_source_with_writable_columns(
  name : RowTypeName,
  table~ : String,
  key~ : String,
  columns : ArrayView[ColumnSpec],
  writable~ : ArrayView[String],
) -> String raise {
  let labels = StringBuilder()
  let seen = Map([])
  for i, label in writable {
    guard is_bare_lower_name(label) &&
      columns.iter().any(column => column.name == label) &&
      !seen.contains(label) else {
      raise InvalidTableColumn(label)
    }
    seen.set(label, ())
    if i != 0 {
      labels.write_string(", ")
    }
    labels.write_string("\"\{label}\"")
  }
  let suffix = ".with_writable_columns([\{labels.to_string()}])"
  render_table_model(name, table, key, columns, suffix)
}

///|
fn render_table_model(
  name : RowTypeName,
  table : String,
  key : String,
  columns : ArrayView[ColumnSpec],
  writable_suffix : String,
) -> String raise {
  let model = render_row_model_source(name, columns)
  let segments = table.split(".").collect()
  guard segments.length() <= 2 &&
    segments.all(segment => is_bare_lower_name(segment.to_owned())) else {
    raise InvalidTable(table)
  }
  let mut key_found = false
  let labels = StringBuilder()
  for i, column in columns {
    let label = column.name
    guard is_bare_lower_name(label) else { raise InvalidTableColumn(label) }
    if label == key && !column.nullable {
      key_found = true
    }
    if i != 0 {
      labels.write_string(", ")
    }
    labels.write_string("\"\{label}\"")
  }
  guard key_found else { raise InvalidKey(key) }
  model +
  "\npub fn \{name.text}::table_schema() -> @db.TableSchema[\{name.text}] raise @db.DbError {\n" +
  "  @db.TableSchema::new(name=\"\{table}\", id_column=\"\{key}\", columns=[\{labels.to_string()}],\n" +
  "    decode=row => @db.RowDecoder::decode(row))\{writable_suffix}\n}\n"
}

///|
fn is_bare_lower_name(text : String) -> Bool {
  guard !text.is_empty() else { return false }
  let first = text.code_unit_at(0)
  guard (first >= 97 && first <= 122) || first == 95 else { return false }
  text[:].all(ch => {
    (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '_'
  })
}
