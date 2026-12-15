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
  // A public projection array is mutable. Never derive write permissions
  // from its contents after construction.
  priv writable : Map[String, Unit]
  decode : (@db.Row) -> T?
}

///|
/// A column name must be a bare name.
///
/// Descriptors and assignment targets use bare column names. A table name
/// can be schema-qualified (`public.users`), and a filter can reference a
/// qualified column (`users.id`).
fn check_column_name(name : String) -> Unit raise PgError {
  match @db.column_name_error(name) {
    Some(message) => raise Invalid(message)
    None => ()
  }
}

///|
/// Build a table description, validating every identifier up front.
/// Only `columns` are writable. Include the key if you assign it explicitly.
pub fn[T] PgTable::new(
  name~ : String,
  id_column~ : String,
  columns~ : Array[String],
  decode~ : (@db.Row) -> T?,
) -> PgTable[T] raise PgError {
  guard @db.is_valid_identifier(name) else {
    raise Invalid("not a plain SQL identifier: " + name)
  }
  check_column_name(id_column)
  let writable = Map([])
  for column in columns {
    check_column_name(column)
    writable.set(column, ())
  }
  { name, id_column, columns: columns.copy(), writable, decode, }
}

///|
/// Check exact declaration membership and PostgreSQL's identifier limit.
/// Read projections and predicates keep their existing identifier rules.
fn[T] PgTable::check_assignments(
  self : PgTable[T],
  values : Array[(String, @db.Value)],
) -> Unit raise PgError {
  for (column, _) in values {
    guard self.writable.contains(column) else {
      raise PgError::Invalid("undeclared write column: " + column)
    }
    // Declared column names have already been validated as ASCII.
    guard column.length() <= 63 else {
      raise PgError::Invalid(
        "PostgreSQL write column exceeds 63 bytes: " + column,
      )
    }
  }
}

///|
/// Reject key names the backend would truncate before issuing keyed writes.
/// The descriptor has already validated the name as a bare ASCII identifier.
fn[T] PgTable::check_write_key(self : PgTable[T]) -> Unit raise PgError {
  guard self.id_column.length() <= 63 else {
    raise PgError::Invalid(
      "PostgreSQL write key column exceeds 63 bytes: " + self.id_column,
    )
  }
}

///|
/// Find one row by primary key. If more than one row matches, raise
/// Invalid before calling the decoder. Use list_where for nonunique keys.
pub async fn[T] PgTable::find(
  self : PgTable[T],
  conn : Conn,
  id : @db.Value,
) -> T? raise PgError {
  let sql = @db.Select::new(self.name)
    .columns(self.columns)
    .where_eq(self.id_column, id)
    .limit(2)
    .to_sql(style=@db.Dollar) catch {
      e => raise Invalid(e.to_string())
    }
  let rows = conn.query_rows(sql.text, params_of(sql.params))
  match rows {
    [] => None
    [row] =>
      match (self.decode)(row) {
        Some(value) => Some(value)
        None => raise Decode("row did not decode for " + self.name)
      }
    _ => raise PgError::Invalid("find matched multiple rows for " + self.name)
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
  self.list_where(conn, [], limit?, offset?)
}

///|
/// Return the primary-key-ordered page matching all predicates. An empty
/// array selects all rows. Offset requires a limit; both are nonnegative.
pub async fn[T] PgTable::list_where(
  self : PgTable[T],
  conn : Conn,
  predicates : Array[@db.Predicate],
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise PgError {
  self.list_query(
    conn,
    @db.Select::new(self.name).where_all(predicates),
    limit?,
    offset?,
  )
}

///|
async fn[T] PgTable::list_query(
  self : PgTable[T],
  conn : Conn,
  query : @db.Select,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise PgError {
  let mut select = query.columns(self.columns).order_by(self.id_column, @db.Asc)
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
  self.count_where(conn, [])
}

///|
/// Count matching rows in the database, without loading them into memory.
/// The same predicate list may be reused with `list_where`.
pub async fn[T] PgTable::count_where(
  self : PgTable[T],
  conn : Conn,
  predicates : Array[@db.Predicate],
) -> Int64 raise PgError {
  count_query(conn, @db.Select::new(self.name).where_all(predicates))
}

///|
async fn count_query(conn : Conn, query : @db.Select) -> Int64 raise PgError {
  let sql = query.to_count_sql(style=@db.Dollar) catch {
    e => raise Invalid(e.to_string())
  }
  let rows = conn.query_rows(sql.text, params_of(sql.params))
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
/// Insert one row and return its integer primary key through RETURNING.
/// An empty assignment list uses the database's DEFAULT VALUES.
/// The declared key name must be at most 63 ASCII bytes.
pub async fn[T] PgTable::insert(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
) -> Int64 raise PgError {
  self.check_assignments(values)
  self.check_write_key()
  let sql = insert_get_sql(self.name, [self.id_column], values)
  read_inserted_id(conn.query_rows(sql.text, params_of(sql.params)))
}

///|
/// The statement returns only the key. Use its position because PostgreSQL
/// folds the name of an unquoted column before returning its label.
fn read_inserted_id(rows : Array[@db.Row]) -> Int64 raise PgError {
  guard !rows.is_empty() else { raise Decode("insert returned no row") }
  guard rows.length() == 1 else {
    raise Decode("insert returned multiple rows")
  }
  let row = rows[0]
  guard row.length() <= 1 else {
    raise Decode("insert returned multiple columns")
  }
  guard row.at(0) is Some(value) else { raise Decode("inserted id missing") }
  guard value.as_int() is Some(id) else {
    raise Decode("inserted id did not decode")
  }
  id
}

///|
/// The statement that inserts a row and returns the columns the caller asked
/// for.
///
/// Split out of `insert_get` so the text can be pinned without a server.
fn insert_get_sql(
  table : String,
  columns : Array[String],
  values : Array[(String, @db.Value)],
) -> @db.Sql raise PgError {
  if columns.length() == 0 {
    raise Invalid("table has no columns to return")
  }
  let names = []
  let params = []
  for entry in values {
    names.push(entry.0)
    params.push(entry.1)
  }
  let mut insert = @db.Insert::new(table).returning_columns(columns)
  if names.length() == 0 {
    insert = insert.default_values()
  } else {
    insert = insert.set(names, params)
  }
  insert.to_sql(style=@db.Dollar) catch {
    e => raise Invalid(e.to_string())
  }
}

///|
/// The statement that updates the rows matching every predicate.
///
/// Split out of `update_where` so the text can be pinned without a server.
fn update_where_sql(
  table : String,
  values : Array[(String, @db.Value)],
  predicates : Array[@db.Predicate],
  filter? : @db.Filter,
) -> @db.Sql raise PgError {
  if predicates.is_empty() && filter is None {
    raise Invalid("update_where requires at least one predicate")
  }
  let mut update = @db.Update::new(table)
  for entry in values {
    update = update.set(entry.0, entry.1)
  }
  for predicate in predicates {
    update = update.where_pred(predicate)
  }
  if filter is Some(group) {
    update = update.where_filter(group)
  }
  update.to_sql(style=@db.Dollar) catch {
    e => raise Invalid(e.to_string())
  }
}

///|
/// The statement that deletes the rows matching every predicate.
///
/// Split out of `delete_where` so the text can be pinned without a server.
fn delete_where_sql(
  table : String,
  predicates : Array[@db.Predicate],
  filter? : @db.Filter,
) -> @db.Sql raise PgError {
  if predicates.is_empty() && filter is None {
    raise Invalid("delete_where requires at least one predicate")
  }
  let mut delete = @db.Delete::new(table)
  for predicate in predicates {
    delete = delete.where_pred(predicate)
  }
  if filter is Some(group) {
    delete = delete.where_filter(group)
  }
  delete.to_sql(style=@db.Dollar) catch {
    e => raise Invalid(e.to_string())
  }
}

///|
/// Insert one row and return the row the server made.
///
/// The row comes back through `RETURNING`, so a server-generated key -- a
/// uuid, not only an integer -- and every DEFAULT column are visible without
/// a second query. Pass no values for a table whose columns are all
/// generated. A result other than one row raises Decode before calling the
/// decoder. Use insert_get_atomic if a decode error must roll back the write.
pub async fn[T] PgTable::insert_get(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
) -> T raise PgError {
  self.read_insert(conn, self.render_insert_get(values))
}

///|
fn[T] PgTable::render_insert_get(
  self : PgTable[T],
  values : Array[(String, @db.Value)],
) -> @db.Sql raise PgError {
  self.check_assignments(values)
  insert_get_sql(self.name, self.columns, values)
}

///|
async fn[T] PgTable::read_insert(
  self : PgTable[T],
  conn : Conn,
  sql : @db.Sql,
) -> T raise PgError {
  let rows = conn.query_rows(sql.text, params_of(sql.params))
  guard !rows.is_empty() else { raise Decode("insert returned no row") }
  guard rows.length() == 1 else {
    raise Decode("insert returned multiple rows")
  }
  match (self.decode)(rows[0]) {
    Some(value) => value
    None => raise Decode("row did not decode for " + self.name)
  }
}

///|
/// Validate the supplied fields, before defaults. Return Err(violations)
/// without I/O, or Ok(the decoded row) through the same RETURNING path as
/// insert_get. Structural and database errors still raise PgError.
pub async fn[T] PgTable::insert_validated(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  validate~ : (@db.Row) -> Array[@validation.Violation],
) -> Result[T, Array[@validation.Violation]] raise PgError {
  // Render first: neither changes to the input nor edits to the validator's
  // copy of the row may change the statement we execute.
  let sql = self.render_insert_get(values)
  let errors = validate(@db.Row::new(values.map(entry => entry.0), sql.params))
  if !errors.is_empty() {
    return Err(errors)
  }
  Ok(self.read_insert(conn, sql))
}

///|
/// Update the rows matching every predicate and return how many changed.
///
/// The affected-row count is the answer an optimistic lock asks: zero means
/// another writer got there first. An empty predicate list is refused, since
/// an unguarded update rewrites the whole table.
pub async fn[T] PgTable::update_where(
  self : PgTable[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  predicates : Array[@db.Predicate],
) -> Int32 raise PgError {
  self.check_assignments(values)
  let sql = update_where_sql(self.name, values, predicates)
  conn.execute_params(sql.text, params_of(sql.params))
}

///|
/// Delete the rows matching every predicate and return how many were
/// removed.
///
/// An empty predicate list is refused, since an unguarded delete empties the
/// whole table.
pub async fn[T] PgTable::delete_where(
  self : PgTable[T],
  conn : Conn,
  predicates : Array[@db.Predicate],
) -> Int32 raise PgError {
  let sql = delete_where_sql(self.name, predicates)
  conn.execute_params(sql.text, params_of(sql.params))
}

///|
/// Update one row by primary key and return the affected-row count.
///
/// A shorthand for `update_where` with a single primary-key predicate.
/// The declared key name must be at most 63 ASCII bytes.
pub async fn[T] PgTable::update(
  self : PgTable[T],
  conn : Conn,
  id : @db.Value,
  values : Array[(String, @db.Value)],
) -> Int32 raise PgError {
  self.check_write_key()
  self.update_where(conn, values, [@db.Predicate::Eq(self.id_column, id)])
}

///|
/// Delete one row by primary key and return the affected-row count.
///
/// A shorthand for `delete_where` with a single primary-key predicate.
/// The declared key name must be at most 63 ASCII bytes.
pub async fn[T] PgTable::delete(
  self : PgTable[T],
  conn : Conn,
  id : @db.Value,
) -> Int32 raise PgError {
  self.check_write_key()
  self.delete_where(conn, [@db.Predicate::Eq(self.id_column, id)])
}
