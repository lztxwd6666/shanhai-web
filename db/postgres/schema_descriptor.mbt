///|
/// Construct a PostgreSQL typed table from an existing declaration.
pub fn[T] PgTable::from_schema(schema : @db.TableSchema[T]) -> PgTable[T] {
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
  }
}
