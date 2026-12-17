///|
/// A typed table declaration reusable across backends. It owns a snapshot
/// of its columns; it does not open connections or inspect a database.
pub struct TableSchema[T] {
  name : String
  id_column : String
  priv projection : Array[String]
  decode : (Row) -> T?
}

///|
/// Validate and snapshot a declaration using portable identifier rules.
/// Backend-specific write restrictions still apply to operations.
pub fn[T] TableSchema::new(
  name~ : String,
  id_column~ : String,
  columns~ : Array[String],
  decode~ : (Row) -> T?,
) -> TableSchema[T] raise DbError {
  check_identifier(name)
  check_column_name(id_column)
  for column in columns {
    check_column_name(column)
  }
  { name, id_column, projection: columns.copy(), decode, }
}

///|
/// Return an independent copy of the configured projection.
pub fn[T] TableSchema::columns(self : TableSchema[T]) -> Array[String] {
  self.projection.copy()
}

///|
/// Construct a SQLite typed table from an existing declaration.
pub fn[T] Table::from_schema(schema : TableSchema[T]) -> Table[T] {
  let columns = schema.columns()
  let writable = Map([])
  for column in columns {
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
