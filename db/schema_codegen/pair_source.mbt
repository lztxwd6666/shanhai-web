///|
/// Emit a row model and a SQLite integer-pair table factory.
pub fn render_int64_pair_model_source(
  name : RowTypeName,
  table~ : String,
  first_key~ : String,
  second_key~ : String,
  columns : ArrayView[ColumnSpec],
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
  "    columns=[\{labels.join(", ")}], decode=row => @db.RowDecoder::decode(row))\n}\n"
}
