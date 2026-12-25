///|
/// A SQLite table keyed by two explicitly ordered, nonnullable integer columns.
/// Use a database-enforced composite primary key on those columns.
struct Int64PairTable[T] {
  table : String
  first_key : String
  second_key : String
  projection : Array[String]
  writable : Map[String, Unit]
  decode : (Row) -> T?
}

///|
/// Describe a composite table; key order is the order of the SQL primary key.
pub fn[T] Int64PairTable::new(
  name~ : String,
  first_key~ : String,
  second_key~ : String,
  columns~ : Array[String],
  decode~ : (Row) -> T?,
) -> Int64PairTable[T] raise DbError {
  check_identifier(name)
  let seen = Map([])
  for column in columns {
    check_column_name(column)
    let folded = column.to_lower()
    guard !seen.contains(folded) else {
      raise DbError::Invalid("duplicate column: " + column)
    }
    seen.set(folded, ())
  }
  guard first_key != second_key &&
    columns.contains(first_key) &&
    columns.contains(second_key) else {
    raise DbError::Invalid("invalid two-column key")
  }
  let writable = Map([])
  for column in columns {
    if column != first_key && column != second_key {
      writable.set(column, ())
    }
  }
  {
    table: name,
    first_key,
    second_key,
    projection: columns.copy(),
    writable,
    decode,
  }
}

///|
/// Restrict assignments to the selected non-key columns without changing
/// the read projection. The input is copied and keys remain immutable.
pub fn[T] Int64PairTable::with_writable_columns(
  self : Int64PairTable[T],
  columns : Array[String],
) -> Int64PairTable[T] raise DbError {
  let writable = Map([])
  for column in columns {
    guard self.writable.contains(column) && !writable.contains(column) else {
      raise DbError::Invalid("invalid writable column: " + column)
    }
    writable.set(column, ())
  }
  { ..self, writable, }
}

///|
fn[T] Int64PairTable::check_values(
  self : Int64PairTable[T],
  values : Array[(String, Value)],
) -> Unit raise DbError {
  for (column, _) in values {
    guard self.writable.contains(column) else {
      raise DbError::Invalid("undeclared non-key write column: " + column)
    }
  }
}

///|
/// Look up a single row using both ordered key components.
pub fn[T] Int64PairTable::find(
  self : Int64PairTable[T],
  conn : Conn,
  key : (Int64, Int64),
) -> T? raise DbError {
  let sql = Select::new(self.table)
    .columns(self.projection)
    .where_eq(self.first_key, Integer(key.0))
    .where_eq(self.second_key, Integer(key.1))
    .limit(2)
    .select_sql(SqliteTable)
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  match stmt.all_checked(sql.params) {
    [] => None
    [row] => {
      guard (self.decode)(sqlite_projection_row(row, self.projection))
        is Some(value) else {
        raise DbError::Decode("composite row did not decode")
      }
      Some(value)
    }
    _ => raise DbError::Invalid("composite key matched multiple rows")
  }
}

///|
/// Insert with an explicit key, returning the SQLite write count, not a rowid.
pub fn[T] Int64PairTable::insert(
  self : Int64PairTable[T],
  conn : Conn,
  key : (Int64, Int64),
  values : Array[(String, Value)],
) -> Int64 raise DbError {
  self.check_values(values)
  let columns = [self.first_key, self.second_key]
  let params = [Integer(key.0), Integer(key.1)]
  for (column, value) in values {
    columns.push(column)
    params.push(value)
  }
  execute_change(
    conn,
    Insert::new(self.table).set(columns, params).render_insert(SqliteTable),
  )
}

///|
/// Update a row by the complete key. The key columns cannot be reassigned.
pub fn[T] Int64PairTable::update(
  self : Int64PairTable[T],
  conn : Conn,
  key : (Int64, Int64),
  values : Array[(String, Value)],
) -> Int64 raise DbError {
  self.check_values(values)
  let mut update = Update::new(self.table)
    .where_eq(self.first_key, Integer(key.0))
    .where_eq(self.second_key, Integer(key.1))
  for (column, value) in values {
    update = update.set(column, value)
  }
  execute_change(conn, update.render_update(SqliteTable, sqlite_abort=false))
}

///|
/// Delete a row by the complete key.
pub fn[T] Int64PairTable::delete(
  self : Int64PairTable[T],
  conn : Conn,
  key : (Int64, Int64),
) -> Int64 raise DbError {
  let sql = Delete::new(self.table)
    .where_eq(self.first_key, Integer(key.0))
    .where_eq(self.second_key, Integer(key.1))
    .render_delete(SqliteTable)
  execute_change(conn, sql)
}
