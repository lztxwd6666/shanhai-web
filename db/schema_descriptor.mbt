///|
/// A typed table declaration reusable across backends. It owns a snapshot
/// of its columns; it does not open connections or inspect a database.
pub struct TableSchema[T] {
  name : String
  id_column : String
  priv projection : Array[String]
  priv writes : Array[String]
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
  {
    name,
    id_column,
    projection: columns.copy(),
    writes: columns.copy(),
    decode,
  }
}

///|
/// Return an independent copy of the configured projection.
pub fn[T] TableSchema::columns(self : TableSchema[T]) -> Array[String] {
  self.projection.copy()
}

///|
/// Return a declaration with a different writable subset of its projection.
/// Every name must be declared exactly once in the subset; an empty list
/// permits no explicit assignments. Reads still project every column.
pub fn[T] TableSchema::with_writable_columns(
  self : TableSchema[T],
  columns : Array[String],
) -> TableSchema[T] raise DbError {
  let seen = Map([])
  for column in columns {
    guard self.projection.contains(column) else {
      raise DbError::Invalid("undeclared write column: " + column)
    }
    guard !seen.contains(column) else {
      raise DbError::Invalid("duplicate write column: " + column)
    }
    seen.set(column, ())
  }
  { ..self, writes: columns.copy(), }
}

///|
/// Return an independent copy of the writable subset. By default it contains
/// every projected column, matching a declaration made with `new`.
pub fn[T] TableSchema::writable_columns(self : TableSchema[T]) -> Array[String] {
  self.writes.copy()
}

///|
/// Construct a SQLite typed table from an existing declaration.
pub fn[T] Table::from_schema(schema : TableSchema[T]) -> Table[T] {
  let columns = schema.columns()
  let writable = Map([])
  for column in schema.writes {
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
