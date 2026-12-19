///|
/// A typed table over the synchronous MySQL/MariaDB driver.
///
/// Identifiers are validated before SQL is built, every value goes through
/// `interpolate_values` (escaped text, decimal numbers, hex blobs, NULL), and
/// rows are decoded from positional raw bytes with optional declared column
/// types. It shares `@db.TableSchema` with SQLite and PostgreSQL.
pub struct Table[T] {
  name : String
  id_column : String
  columns : Array[String]
  // A public projection array is mutable. Never derive write permissions
  // from its contents after construction.
  priv writable : Map[String, Unit]
  decode : (@db.Row) -> T?
  priv types : Map[String, ColumnType]
}

///|
fn mysql_invalid(message : String) -> MysqlError {
  MysqlError::Query(message)
}

///|
fn mysql_builder_error(error : @db.DbError) -> MysqlError {
  MysqlError::Query(error.to_string())
}

///|
/// Build a table description, validating every identifier up front. Only
/// `columns` are writable. Optional `types` declares how selected result
/// columns decode (strict Text, decimal Int, Real, or raw Bytes).
pub fn[T] Table::new(
  name~ : String,
  id_column~ : String,
  columns~ : Array[String],
  decode~ : (@db.Row) -> T?,
  types~ : Map[String, ColumnType] = Map([]),
) -> Table[T] raise MysqlError {
  guard @db.is_valid_identifier(name) else {
    raise mysql_invalid("not a plain SQL identifier: " + name)
  }
  match @db.column_name_error(id_column) {
    Some(message) => raise mysql_invalid(message)
    None => ()
  }
  let writable = Map([])
  for column in columns {
    match @db.column_name_error(column) {
      Some(message) => raise mysql_invalid(message)
      None => ()
    }
    writable.set(column, ())
  }
  { name, id_column, columns: columns.copy(), writable, decode, types, }
}

///|
fn[T] Table::check_assignments(
  self : Table[T],
  values : Array[(String, @db.Value)],
) -> Unit raise MysqlError {
  for (column, _) in values {
    guard self.writable.contains(column) else {
      raise mysql_invalid("undeclared write column: " + column)
    }
  }
}

///|
fn[T] Table::fetch_values(
  self : Table[T],
  conn : Conn,
  sql : @db.Sql,
) -> Array[Array[@db.Value]] raise MysqlError {
  let raw_rows = conn.query_bytes_values(sql.text, sql.params)
  let rows = []
  for cells in raw_rows {
    guard cells.length() == self.columns.length() else {
      raise mysql_invalid("result column count does not match table projection")
    }
    let values = []
    for i, column in self.columns {
      values.push(decode_cell(cells[i], self.types.get(column), column=i))
    }
    rows.push(values)
  }
  rows
}

///|
fn[T] Table::decode_values(
  self : Table[T],
  values : Array[@db.Value],
) -> T raise MysqlError {
  match (self.decode)(@db.Row::new(self.columns.copy(), values)) {
    Some(value) => value
    None => raise mysql_invalid("row did not decode for " + self.name)
  }
}

///|
/// Find one row by primary key. Multiple matches fail before decoding.
pub fn[T] Table::find(
  self : Table[T],
  conn : Conn,
  id : @db.Value,
) -> T? raise MysqlError {
  let sql = @db.Select::new(self.name)
    .columns(self.columns)
    .where_eq(self.id_column, id)
    .limit(2)
    .to_sql() catch {
      error => raise mysql_builder_error(error)
    }
  match self.fetch_values(conn, sql) {
    [] => None
    [row] => Some(self.decode_values(row))
    _ => raise mysql_invalid("find matched multiple rows for " + self.name)
  }
}

///|
/// List rows ordered by primary key.
pub fn[T] Table::list(
  self : Table[T],
  conn : Conn,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise MysqlError {
  self.list_where(conn, [], limit?, offset?)
}

///|
/// Return the primary-key-ordered page matching all predicates. An empty
/// array selects all rows; offset requires a limit; bounds are nonnegative.
pub fn[T] Table::list_where(
  self : Table[T],
  conn : Conn,
  predicates : Array[@db.Predicate],
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise MysqlError {
  self.list_query(
    conn,
    @db.Select::new(self.name).where_all(predicates),
    limit?,
    offset?,
  )
}

///|
fn[T] Table::list_query(
  self : Table[T],
  conn : Conn,
  query : @db.Select,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise MysqlError {
  let mut select = query.columns(self.columns).order_by(self.id_column, @db.Asc)
  match limit {
    Some(n) => select = select.limit(n)
    None => ()
  }
  match offset {
    Some(n) => select = select.offset(n)
    None => ()
  }
  let sql = select.to_sql() catch { error => raise mysql_builder_error(error) }
  let out = []
  for row in self.fetch_values(conn, sql) {
    out.push(self.decode_values(row))
  }
  out
}

///|
/// Count rows.
pub fn[T] Table::count(self : Table[T], conn : Conn) -> Int64 raise MysqlError {
  self.count_where(conn, [])
}

///|
/// Count matching rows without loading them into memory.
pub fn[T] Table::count_where(
  self : Table[T],
  conn : Conn,
  predicates : Array[@db.Predicate],
) -> Int64 raise MysqlError {
  let query = @db.Select::new(self.name).where_all(predicates)
  let sql = query.to_count_sql() catch {
    error => raise mysql_builder_error(error)
  }
  count_rows(conn, sql)
}

///|
fn count_rows(conn : Conn, sql : @db.Sql) -> Int64 raise MysqlError {
  let rows = conn.query_bytes_values(sql.text, sql.params)
  match rows {
    [cells] if cells.length() == 1 =>
      match decode_cell(cells[0], Some(Int), column=0) {
        @db.Integer(n) => n
        _ => raise mysql_invalid("count did not decode")
      }
    _ => raise mysql_invalid("count query returned an unexpected row shape")
  }
}

///|
fn[T] Table::render_insert(
  self : Table[T],
  values : Array[(String, @db.Value)],
) -> @db.Sql raise MysqlError {
  self.check_assignments(values)
  let columns = values.map(entry => entry.0)
  let params = values.map(entry => entry.1)
  let builder = if columns.is_empty() {
    @db.Insert::new(self.name).default_values()
  } else {
    @db.Insert::new(self.name).set(columns, params)
  }
  builder.to_sql() catch {
    error => raise mysql_builder_error(error)
  }
}

///|
/// Insert one row and return the connector insert ID (zero when none).
/// An empty assignment list uses DEFAULT VALUES.
pub fn[T] Table::insert(
  self : Table[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
) -> Int64 raise MysqlError {
  let sql = self.render_insert(values)
  let (affected, insert_id) = conn.execute_values_with_insert_id(
    sql.text,
    sql.params,
  )
  guard affected == 1L else {
    raise mysql_invalid("insert did not insert one row")
  }
  match insert_id {
    Some(id) => id.reinterpret_as_int64()
    None => 0L
  }
}

///|
fn[T] Table::render_insert_get(
  self : Table[T],
  values : Array[(String, @db.Value)],
) -> @db.Sql raise MysqlError {
  guard !self.columns.is_empty() else {
    raise mysql_invalid("table has no columns to return")
  }
  self.check_assignments(values)
  let columns = values.map(entry => entry.0)
  let params = values.map(entry => entry.1)
  if columns.is_empty() {
    return {
      text: "INSERT INTO " +
      self.name +
      " () VALUES () RETURNING " +
      self.columns.join(", "),
      params: [],
    }
  }
  let builder = @db.Insert::new(self.name)
    .set(columns, params)
    .returning_columns(self.columns)
  builder.to_sql() catch {
    error => raise mysql_builder_error(error)
  }
}

///|
fn[T] Table::read_insert(
  self : Table[T],
  conn : Conn,
  sql : @db.Sql,
) -> T raise MysqlError {
  match self.fetch_values(conn, sql) {
    [row] => self.decode_values(row)
    [] => raise mysql_invalid("insert returned no row")
    _ => raise mysql_invalid("insert returned multiple rows")
  }
}

///|
/// Insert one row and return the row the server made through `RETURNING`
/// (MariaDB 10.5+; Oracle MySQL 8 rejects the syntax). A non-single result or
/// decode rejection raises; this is the same statement-level atomicity model
/// as PostgreSQL `insert_get`.
pub fn[T] Table::insert_get(
  self : Table[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
) -> T raise MysqlError {
  self.read_insert(conn, self.render_insert_get(values))
}

///|
/// Validate supplied fields before defaults, then insert and return the row.
/// Return Err(violations) without I/O; structural/database errors still raise.
pub fn[T] Table::insert_validated(
  self : Table[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  validate~ : (@db.Row) -> Array[@validation.Violation],
) -> Result[T, Array[@validation.Violation]] raise MysqlError {
  let sql = self.render_insert_get(values)
  let errors = validate(@db.Row::new(values.map(entry => entry.0), sql.params))
  if !errors.is_empty() {
    return Err(errors)
  }
  Ok(self.read_insert(conn, sql))
}

///|
fn[T] Table::update_where_sql(
  self : Table[T],
  values : Array[(String, @db.Value)],
  predicates : Array[@db.Predicate],
  filter? : @db.Filter,
) -> @db.Sql raise MysqlError {
  if predicates.is_empty() && filter is None {
    raise mysql_invalid("update_where requires at least one predicate")
  }
  self.check_assignments(values)
  let mut update = @db.Update::new(self.name)
  for (column, value) in values {
    update = update.set(column, value)
  }
  for predicate in predicates {
    update = update.where_pred(predicate)
  }
  if filter is Some(group) {
    update = update.where_filter(group)
  }
  update.to_sql() catch {
    error => raise mysql_builder_error(error)
  }
}

///|
/// Update the rows matching every predicate and return how many changed.
/// An empty predicate list is refused.
pub fn[T] Table::update_where(
  self : Table[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  predicates : Array[@db.Predicate],
) -> Int64 raise MysqlError {
  let sql = self.update_where_sql(values, predicates)
  conn.execute_values(sql.text, sql.params)
}

///|
/// Update one row by primary key and return the changed-row count.
/// MySQL reports changed rows, so assigning identical values returns zero.
pub fn[T] Table::update(
  self : Table[T],
  conn : Conn,
  id : @db.Value,
  values : Array[(String, @db.Value)],
) -> Int64 raise MysqlError {
  self.update_where(conn, values, [@db.Predicate::Eq(self.id_column, id)])
}

///|
/// Delete the rows matching every predicate and return how many were removed.
/// An empty predicate list is refused.
pub fn[T] Table::delete_where(
  self : Table[T],
  conn : Conn,
  predicates : Array[@db.Predicate],
) -> Int64 raise MysqlError {
  guard !predicates.is_empty() else {
    raise mysql_invalid("delete_where requires at least one predicate")
  }
  let mut delete = @db.Delete::new(self.name)
  for predicate in predicates {
    delete = delete.where_pred(predicate)
  }
  let sql = delete.to_sql() catch { error => raise mysql_builder_error(error) }
  conn.execute_values(sql.text, sql.params)
}

///|
/// Delete one row by primary key and return the removed-row count.
pub fn[T] Table::delete(
  self : Table[T],
  conn : Conn,
  id : @db.Value,
) -> Int64 raise MysqlError {
  self.delete_where(conn, [@db.Predicate::Eq(self.id_column, id)])
}

///|
/// Report whether any row matches all predicates (empty tests table nonempty).
pub fn[T] Table::exists_where(
  self : Table[T],
  conn : Conn,
  predicates : Array[@db.Predicate],
) -> Bool raise MysqlError {
  let sql = @db.exists_where_sql(self.name, predicates) catch {
    error => raise mysql_builder_error(error)
  }
  !conn.query_bytes_values(sql.text, sql.params).is_empty()
}
