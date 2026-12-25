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
  // A public projection array is mutable. Never derive write permissions
  // from its contents after construction.
  priv writable : Map[String, Unit]
  decode : (Row) -> T?
}

///|
/// Why `name` is not usable as a column name, or `None` when it is.
///
/// Descriptors, assignment targets and RETURNING columns use bare names.
/// Use qualified names only when naming tables or referencing columns in
/// read expressions and filters. SQLite and PostgreSQL share this check
/// while keeping separate error types.
pub fn column_name_error(name : String) -> String? {
  if !is_identifier(name) {
    Some("not a plain SQL identifier: " + name)
  } else if name.contains(".") {
    Some("column name must not be qualified: " + name)
  } else {
    None
  }
}

///|
/// A column name must be a bare name.
///
/// Descriptors and assignment targets use bare column names. A table name
/// can be schema-qualified (`public.users`), and a filter can reference a
/// qualified column (`users.id`).
fn check_column_name(name : String) -> Unit raise DbError {
  match column_name_error(name) {
    Some(message) => raise DbError::Invalid(message)
    None => ()
  }
}

///|
/// Build a table description. Identifiers are validated here so a bad name
/// fails at startup rather than on the first request.
/// Only `columns` are writable. Include the key if you assign it explicitly.
pub fn[T] Table::new(
  name~ : String,
  id_column~ : String,
  columns~ : Array[String],
  decode~ : (Row) -> T?,
) -> Table[T] raise DbError {
  check_identifier(name)
  check_column_name(id_column)
  let writable = Map([])
  for column in columns {
    check_column_name(column)
    writable.set(column, ())
  }
  { name, id_column, columns: columns.copy(), writable, decode, }
}

///|
/// Check assignments against the declaration, not the database schema.
/// Filters may still refer to columns outside the projection.
fn[T] Table::check_assignments(
  self : Table[T],
  values : Array[(String, Value)],
) -> Unit raise DbError {
  for (column, _) in values {
    guard self.writable.contains(column) else {
      raise DbError::Invalid("undeclared write column: " + column)
    }
  }
}

///|
/// Find one row by primary key. If more than one row matches, raise
/// Invalid before calling the decoder. Use list_where for nonunique keys.
pub fn[T] Table::find(
  self : Table[T],
  conn : Conn,
  id : Value,
) -> T? raise DbError {
  let query = Select::new(self.name)
    .columns(self.columns)
    .where_eq(self.id_column, id)
    .limit(2)
  let sql = query.select_sql(SqliteTable)
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  match stmt.all_checked(sql.params) {
    [] => None
    [row] =>
      match (self.decode)(sqlite_projection_row(row, query.columns)) {
        Some(value) => Some(value)
        None => raise DbError::Decode("row did not decode for " + self.name)
      }
    _ => raise DbError::Invalid("find matched multiple rows for " + self.name)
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
  self.list_where(conn, [], limit?, offset?)
}

///|
/// Return the primary-key-ordered page matching all predicates. An empty
/// array selects all rows. Offset requires a limit; both are nonnegative.
pub fn[T] Table::list_where(
  self : Table[T],
  conn : Conn,
  predicates : Array[Predicate],
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise DbError {
  self.list_query(
    conn,
    Select::new(self.name).where_all(predicates),
    limit?,
    offset?,
  )
}

///|
fn[T] Table::list_query(
  self : Table[T],
  conn : Conn,
  query : Select,
  limit? : Int32,
  offset? : Int32,
) -> Array[T] raise DbError {
  let mut select = query.columns(self.columns).order_by(self.id_column, Asc)
  match limit {
    Some(n) => select = select.limit(n)
    None => ()
  }
  match offset {
    Some(n) => select = select.offset(n)
    None => ()
  }
  let sql = select.select_sql(SqliteTable)
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  let rows = stmt.all_checked(sql.params)
  let out = []
  for row in rows {
    match (self.decode)(sqlite_projection_row(row, select.columns)) {
      Some(value) => out.push(value)
      None => raise DbError::Decode("row did not decode for " + self.name)
    }
  }
  out
}

///|
/// Count rows.
pub fn[T] Table::count(self : Table[T], conn : Conn) -> Int64 raise DbError {
  self.count_where(conn, [])
}

///|
/// Count matching rows in the database, without loading them into memory.
/// The same predicate list may be reused with `list_where`.
pub fn[T] Table::count_where(
  self : Table[T],
  conn : Conn,
  predicates : Array[Predicate],
) -> Int64 raise DbError {
  count_query(conn, Select::new(self.name).where_all(predicates))
}

///|
fn count_query(conn : Conn, query : Select) -> Int64 raise DbError {
  let sql = query.count_sql(SqliteTable)
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  let row = stmt.first(sql.params)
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
/// Insert into a SQLite rowid table and return its rowid. An empty assignment
/// list uses DEFAULT VALUES. A skipped insert raises DbError::Step.
/// Use insert_get for a typed key or a WITHOUT ROWID table.
pub fn[T] Table::insert(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
) -> Int64 raise DbError {
  self.check_assignments(values)
  let sql = insert_from_values(self.name, values).render_insert(SqliteTable)
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.execute(sql.params)
  // IGNORE leaves the last successful rowid on the connection. A real
  // insert can reuse that same number, so compare the change count instead.
  guard conn.changes() == 1L else {
    raise DbError::Step("insert did not insert one row")
  }
  conn.last_insert_rowid()
}

///|
/// Insert one row and return the row the server made.
///
/// The row comes back through `RETURNING`, so a server-generated key and
/// every DEFAULT column are visible without a second query. Pass no values
/// for a table whose columns are all generated. Needs SQLite 3.35 or newer.
pub fn[T] Table::insert_get(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
) -> T raise DbError {
  self.read_insert(conn, self.render_insert_get(values))
}

///|
fn[T] Table::render_insert_get(
  self : Table[T],
  values : Array[(String, Value)],
  sqlite_abort~ : Bool = false,
) -> ProjectedSql raise DbError {
  if self.columns.length() == 0 {
    raise DbError::Invalid("table has no columns to return")
  }
  self.check_assignments(values)
  let insert = insert_from_values(self.name, values).returning_columns(
    self.columns,
  )
  {
    sql: insert.render_insert(SqliteTable, sqlite_abort~),
    columns: insert.returning,
  }
}

///|
fn[T] Table::read_insert(
  self : Table[T],
  conn : Conn,
  projected : ProjectedSql,
) -> T raise DbError {
  let sql = projected.sql
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  match stmt.first_checked(sql.params) {
    Some(row) =>
      match (self.decode)(sqlite_projection_row(row, projected.columns)) {
        Some(value) => value
        None => raise DbError::Decode("row did not decode for " + self.name)
      }
    None => raise DbError::Decode("insert returned no row")
  }
}

///|
/// Validate the supplied fields, before defaults. Return Err(violations)
/// without I/O, or Ok(the decoded row) through the same RETURNING path as
/// insert_get. Structural and database errors still raise DbError.
pub fn[T] Table::insert_validated(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
  validate~ : (Row) -> Array[@validation.Violation],
) -> Result[T, Array[@validation.Violation]] raise DbError {
  // Render first: neither changes to the input nor edits to the validator's
  // copy of the row may change the statement we execute.
  let projected = self.render_insert_get(values)
  let errors = validate(
    Row::new(values.map(entry => entry.0), projected.sql.params),
  )
  if !errors.is_empty() {
    return Err(errors)
  }
  Ok(self.read_insert(conn, projected))
}

///|
/// Update the rows matching every predicate and return SQLite's change count.
///
/// An ordinary matching UPDATE can count a row even if the assigned values
/// are identical. Treat zero as an unmatched guard only when the schema
/// cannot suppress the write (for example, via a trigger). An empty
/// predicate list is refused since it would target the entire table.
pub fn[T] Table::update_where(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
  predicates : Array[Predicate],
) -> Int64 raise DbError {
  execute_change(conn, self.render_update_where(values, predicates))
}

///|
fn[T] Table::render_update_where(
  self : Table[T],
  values : Array[(String, Value)],
  predicates : Array[Predicate],
  filter? : Filter,
) -> Sql raise DbError {
  if predicates.is_empty() && filter is None {
    raise DbError::Invalid("update_where requires at least one predicate")
  }
  self.check_assignments(values)
  let mut update = Update::new(self.name)
  for entry in values {
    update = update.set(entry.0, entry.1)
  }
  for predicate in predicates {
    update = update.where_pred(predicate)
  }
  if filter is Some(group) {
    update = update.where_filter(group)
  }
  update.render_update(SqliteTable, sqlite_abort=false)
}

///|
/// Delete the rows matching every predicate and return how many were
/// removed.
///
/// An empty predicate list is refused, since an unguarded delete empties the
/// whole table.
pub fn[T] Table::delete_where(
  self : Table[T],
  conn : Conn,
  predicates : Array[Predicate],
) -> Int64 raise DbError {
  if predicates.length() == 0 {
    raise DbError::Invalid("delete_where requires at least one predicate")
  }
  let mut delete = Delete::new(self.name)
  for predicate in predicates {
    delete = delete.where_pred(predicate)
  }
  execute_change(conn, delete.render_delete(SqliteTable))
}

///|
fn execute_change(conn : Conn, sql : Sql) -> Int64 raise DbError {
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.execute(sql.params)
  conn.changes()
}

///|
/// Update one row by primary key and return SQLite's change count.
///
/// Shorthand for `update_where`; the count does not compare the old and new values.
pub fn[T] Table::update(
  self : Table[T],
  conn : Conn,
  id : Value,
  values : Array[(String, Value)],
) -> Int64 raise DbError {
  self.update_where(conn, values, [Predicate::Eq(self.id_column, id)])
}

///|
/// Delete one row by primary key and return the number of removed rows.
///
/// A shorthand for `delete_where` with a single primary-key predicate.
pub fn[T] Table::delete(
  self : Table[T],
  conn : Conn,
  id : Value,
) -> Int64 raise DbError {
  self.delete_where(conn, [Predicate::Eq(self.id_column, id)])
}
