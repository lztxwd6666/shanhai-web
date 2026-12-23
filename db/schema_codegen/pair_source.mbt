///|
/// Emit a row model and a SQLite integer-pair table factory.
pub fn render_int64_pair_model_source(
  name : RowTypeName,
  table~ : String,
  first_key~ : String,
  second_key~ : String,
  columns : ArrayView[ColumnSpec],
) -> String raise {
  render_pair_source(name, table, first_key, second_key, columns, "")
}

///|
/// Emit a pair-key model with an explicit writable subset of non-key columns.
pub fn render_int64_pair_model_source_with_writable_columns(
  name : RowTypeName,
  table~ : String,
  first_key~ : String,
  second_key~ : String,
  columns : ArrayView[ColumnSpec],
  writable~ : ArrayView[String],
) -> String raise {
  let labels = []
  let seen = Map([])
  for label in writable {
    guard is_bare_lower_name(label) &&
      label != first_key &&
      label != second_key &&
      columns.any(column => column.name == label) &&
      !seen.contains(label) else {
      raise InvalidTableColumn(label)
    }
    seen.set(label, ())
    labels.push("\"\{label}\"")
  }
  render_pair_source(
    name,
    table,
    first_key,
    second_key,
    columns,
    ".with_writable_columns([\{labels.join(", ")}])",
  )
}

///|
fn render_pair_source(
  name : RowTypeName,
  table : String,
  first_key : String,
  second_key : String,
  columns : ArrayView[ColumnSpec],
  suffix : String,
) -> String raise {
  let model = render_row_model_source(name, columns)
  let segments = table.split(".").collect()
  guard segments.length() == 2 &&
    segments[0].to_owned() == "main" &&
    is_bare_lower_name(segments[1].to_owned()) else {
    raise InvalidTable(table)
  }
  let labels = []
  let keys = Map([])
  for column in columns {
    guard is_bare_lower_name(column.name) else {
      raise InvalidTableColumn(column.name)
    }
    labels.push("\"\{column.name}\"")
    if column.kind is Integer && !column.nullable {
      keys.set(column.name, ())
    }
  }
  guard first_key != second_key &&
    keys.contains(first_key) &&
    keys.contains(second_key) else {
    raise InvalidKey(first_key + "," + second_key)
  }
  model +
  "\n///|\n/// Create a SQLite table with key order (\{first_key}, \{second_key}).\n" +
  "pub fn \{name.text}::composite_table() -> @db.Int64PairTable[\{name.text}] raise @db.DbError {\n" +
  "  @db.Int64PairTable::new(name=\"\{table}\", first_key=\"\{first_key}\", second_key=\"\{second_key}\",\n" +
  "    columns=[\{labels.join(", ")}], decode=row => @db.RowDecoder::decode(row))\{suffix}\n}\n"
}
