///|
/// Construct a MySQL typed table from the shared declaration. Column result
/// types are not embedded in `TableSchema`, so generic decoding is used:
/// valid UTF-8 becomes Text, arbitrary bytes become Blob, SQL NULL becomes
/// Null. Use `Table::new(types~=...)` when exact binary/text decoding matters.
pub fn[T] Table::from_schema(schema : @db.TableSchema[T]) -> Table[T] {
  let columns = schema.columns()
  let writable = Map([])
  for column in schema.writable_columns() {
    writable.set(column, ())
  }
  {
    name: schema.name,
    id_column: schema.id_column,
    columns,
    writable,
    decode: schema.decode,
    types: Map([]),
  }
}
