///|
/// A typed table: the ORM-shaped layer over `Conn`.
///
/// MoonBit has no reflection, so a caller supplies the table name, key column,
/// selectable columns, and a decoder. The table then owns the safe CRUD shapes
/// — identifiers are validated, every value is a parameter, and a row that
/// does not decode is an error rather than a silent skip.
pub struct Table[T] {
  name : String
  id_column : String
  columns : Array[String]
  decode : (Row) -> T?
}

///|
/// Build a table description. Identifiers are validated here so a bad name
/// fails at startup rather than on the first request.
pub fn[T] Table::new(
  name~ : String,
  id_column~ : String,
  columns~ : Array[String],
  decode~ : (Row) -> T?,
) -> Table[T] raise DbError {
  check_identifier(name)
  check_identifier(id_column)
  for column in columns {
    check_identifier(column)
  }
  { name, id_column, columns, decode, }
}

///|
/// Find one row by primary key.
pub fn[T] Table::find(
  self : Table[T],
  conn : Conn,
  id : Value,
) -> T? raise DbError {
  let sql = Select::new(self.name)
    .columns(self.columns)
    .where_eq(self.id_column, id)
    .limit(1)
    .to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  match stmt.first(sql.params) {
    Some(row) =>
      match (self.decode)(row) {
        Some(value) => Some(value)
        None => raise DbError::Decode("row did not decode for " + self.name)
      }
    None => None
  }
}

///|
/// List rows ordered by primary key.
pub fn[T] Table::list(
  self : Table[T],
  conn : Conn,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise DbError {
  let mut select = Select::new(self.name)
    .columns(self.columns)
    .order_by(self.id_column, Asc)
  match limit {
    Some(n) => select = select.limit(n)
    None => ()
  }
  match offset {
    Some(n) => select = select.offset(n)
    None => ()
  }
  let sql = select.to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  let rows = stmt.all(sql.params)
  let out = []
  for row in rows {
    match (self.decode)(row) {
      Some(value) => out.push(value)
      None => raise DbError::Decode("row did not decode for " + self.name)
    }
  }
  out
}

///|
/// Count rows.
pub fn[T] Table::count(self : Table[T], conn : Conn) -> Int64 raise DbError {
  check_identifier(self.name)
  let stmt = conn.prepare("SELECT COUNT(*) AS n FROM " + self.name)
  defer stmt.finalize()
  let row = stmt.first([])
  match row {
    Some(r) =>
      match r.get("n") {
        Some(value) =>
          match value.as_int() {
            Some(n) => n
            None => raise DbError::Decode("count did not decode")
          }
        None => raise DbError::Decode("count column missing")
      }
    None => raise DbError::Decode("count query returned no row")
  }
}

///|
/// Insert one row and return its rowid.
pub fn[T] Table::insert(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
) -> Int64 raise DbError {
  let columns = []
  let params = []
  for entry in values {
    columns.push(entry.0)
    params.push(entry.1)
  }
  let sql = Insert::new(self.name).set(columns, params).to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.execute(sql.params)
  conn.last_insert_rowid()
}

///|
/// Update one row by primary key and return the number of changed rows.
pub fn[T] Table::update(
  self : Table[T],
  conn : Conn,
  id : Value,
  values : Array[(String, Value)],
) -> Int64 raise DbError {
  let mut update = Update::new(self.name)
  for entry in values {
    update = update.set(entry.0, entry.1)
  }
  let sql = update.where_eq(self.id_column, id).to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.execute(sql.params)
  conn.changes()
}

///|
/// Delete one row by primary key and return the number of removed rows.
pub fn[T] Table::delete(
  self : Table[T],
  conn : Conn,
  id : Value,
) -> Int64 raise DbError {
  let sql = Delete::new(self.name).where_eq(self.id_column, id).to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.execute(sql.params)
  conn.changes()
}
