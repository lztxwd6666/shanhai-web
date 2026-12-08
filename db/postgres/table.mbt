///|
/// A typed table over the PostgreSQL driver.
///
/// Same shape as `@db.Table`, but every operation is asynchronous and uses
/// `$n` placeholders through the extended-query protocol. The shared query
/// builder supplies the statement text; this layer only converts values to
/// `Param` and rows to the caller's type.
pub struct PgTable[T] {
  name : String
  id_column : String
  columns : Array[String]
  decode : (@db.Row) -> T?
}

///|
/// Build a table description, validating every identifier up front.
pub fn[T] PgTable::new(
  name~ : String,
  id_column~ : String,
  columns~ : Array[String],
  decode~ : (@db.Row) -> T?,
) -> PgTable[T] raise PgError {
  guard @db.is_valid_identifier(name) else {
    raise Invalid("not a plain SQL identifier: " + name)
  }
  guard @db.is_valid_identifier(id_column) else {
    raise Invalid("not a plain SQL identifier: " + id_column)
  }
  for column in columns {
    guard @db.is_valid_identifier(column) else {
      raise Invalid("not a plain SQL identifier: " + column)
    }
  }
  { name, id_column, columns, decode, }
}

///|
/// Find one row by primary key.
pub async fn[T] PgTable::find(
  self : PgTable[T],
  conn : Conn,
  id : @db.Value,
) -> T? raise PgError {
  let sql = @db.Select::new(self.name)
    .columns(self.columns)
    .where_eq(self.id_column, id)
    .limit(1)
    .to_sql(style=@db.Dollar) catch {
      e => raise Invalid(e.to_string())
    }
  let rows = conn.query_rows(sql.text, params_of(sql.params))
  if rows.length() == 0 {
    return None
  }
  match (self.decode)(rows[0]) {
    Some(value) => Some(value)
    None => raise Decode("row did not decode for " + self.name)
  }
}

///|
/// List rows ordered by primary key.
pub async fn[T] PgTable::list(
  self : PgTable[T],
  conn : Conn,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise PgError {
  let mut select = @db.Select::new(self.name)
    .columns(self.columns)
    .order_by(self.id_column, @db.Asc)
  match limit {
    Some(n) => select = select.limit(n)
    None => ()
  }
  match offset {
    Some(n) => select = select.offset(n)
    None => ()
  }
  let sql = select.to_sql(style=@db.Dollar) catch {
    e => raise Invalid(e.to_string())
  }
  let rows = conn.query_rows(sql.text, params_of(sql.params))
  let out = []
  for row in rows {
    match (self.decode)(row) {
      Some(value) => out.push(value)
      None => raise Decode("row did not decode for " + self.name)
    }
  }
  out
}

///|
/// Count rows.
pub async fn[T] PgTable::count(
  self : PgTable[T],
  conn : Conn,
) -> Int64 raise PgError {
  let rows = conn.query_rows("SELECT COUNT(*) AS n FROM " + self.name, [])
  if rows.length() == 0 {
    raise Decode("count query returned no row")
  }
  match rows[0].get("n") {
    Some(value) =>
      match value.as_int() {
        Some(n) => n
        None => raise Decode("count did not decode")
      }
    None => raise Decode("count column missing")
  }
}

///|
/// Insert one row and return the value of its primary key, read through
/// `RETURNING`.
pub async fn[T] PgTable::insert(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
) -> Int64 raise PgError {
  let columns = []
  let params = []
  for entry in values {
    columns.push(entry.0)
    params.push(entry.1)
  }
  let sql = @db.Insert::new(self.name)
    .set(columns, params)
    .returning(self.id_column)
    .to_sql(style=@db.Dollar) catch {
      e => raise Invalid(e.to_string())
    }
  let rows = conn.query_rows(sql.text, params_of(sql.params))
  if rows.length() == 0 {
    raise Decode("insert returned no row")
  }
  match rows[0].get(self.id_column) {
    Some(value) =>
      match value.as_int() {
        Some(n) => n
        None => raise Decode("inserted id did not decode")
      }
    None => raise Decode("inserted id missing")
  }
}

///|
/// Update one row by primary key and return the affected-row count.
pub async fn[T] PgTable::update(
  self : PgTable[T],
  conn : Conn,
  id : @db.Value,
  values : Array[(String, @db.Value)],
) -> Int32 raise PgError {
  let mut update = @db.Update::new(self.name)
  for entry in values {
    update = update.set(entry.0, entry.1)
  }
  let sql = update.where_eq(self.id_column, id).to_sql(style=@db.Dollar) catch {
      e => raise Invalid(e.to_string())
    }
  conn.execute_params(sql.text, params_of(sql.params))
}

///|
/// Delete one row by primary key and return the affected-row count.
pub async fn[T] PgTable::delete(
  self : PgTable[T],
  conn : Conn,
  id : @db.Value,
) -> Int32 raise PgError {
  let sql = @db.Delete::new(self.name)
    .where_eq(self.id_column, id)
    .to_sql(style=@db.Dollar) catch {
      e => raise Invalid(e.to_string())
    }
  conn.execute_params(sql.text, params_of(sql.params))
}
