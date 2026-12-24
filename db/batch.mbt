///|
/// Maximum parameters in one batch statement, not one transaction.
fn batch_bind_limit(style : Placeholder) -> Int32 {
  match style {
    Question => 999
    Dollar => 65535
  }
}

///|
/// Render one bound INSERT with the same ordered columns in every row.
/// Empty batches and empty rows are invalid. The bind budget is 999 for
/// Question (including legacy SQLite) and 65,535 for the PostgreSQL wire.
pub fn Insert::batch_sql(
  table : String,
  rows : Array[Array[(String, Value)]],
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  render_batch_insert(table, rows, Shared(style), sqlite_abort=false)
}

///|
fn render_batch_insert(
  table : String,
  rows : Array[Array[(String, Value)]],
  mode : RenderMode,
  sqlite_abort~ : Bool,
) -> Sql raise DbError {
  guard !rows.is_empty() && !rows[0].is_empty() else {
    raise DbError::Invalid("insert_many requires nonempty rows")
  }
  let width = rows[0].length()
  let max_binds = batch_bind_limit(mode.placeholder())
  // Divide before multiplying so malformed dimensions cannot wrap Int32.
  guard rows.length() <= max_binds / width else {
    raise DbError::Invalid("insert_many exceeds the parameter limit")
  }
  let columns = rows[0].map(entry => entry.0)
  let values = []
  for row in rows {
    guard row.length() == width else {
      raise DbError::Invalid("insert_many rows have different lengths")
    }
    let cells = []
    for i, entry in row {
      guard entry.0 == columns[i] else {
        raise DbError::Invalid("insert_many requires identical ordered columns")
      }
      cells.push(entry.1)
    }
    values.push(cells)
  }
  // Do not call Insert::row repeatedly: each append copies the row list.
  let insert = Insert::new(table)
  { ..insert, columns, rows: values, }.render_insert(mode, sqlite_abort~)
}

///|
/// Insert a nonempty batch atomically, returning the number of inserted rows.
/// Each row uses the same declared, ordered names as the first row.
pub fn[T] Table::insert_many(
  self : Table[T],
  conn : Conn,
  rows : Array[Array[(String, Value)]],
) -> Int64 raise DbError {
  self.insert_batch(conn, rows, sqlite_abort=false)
}

///|
/// Insert a nonempty batch, overriding SQLite schema conflict policies
/// with OR ABORT. A failure rolls back this batch rather than replacing
/// an existing row or rolling back the caller's transaction. Database
/// triggers can still have side effects or explicitly abort the transaction.
pub fn[T] Table::insert_many_strict(
  self : Table[T],
  conn : Conn,
  rows : Array[Array[(String, Value)]],
) -> Int64 raise DbError {
  self.insert_batch(conn, rows, sqlite_abort=true)
}

///|
fn[T] Table::insert_batch(
  self : Table[T],
  conn : Conn,
  rows : Array[Array[(String, Value)]],
  sqlite_abort~ : Bool,
) -> Int64 raise DbError {
  if !rows.is_empty() {
    self.check_assignments(rows[0])
  }
  let sql = render_batch_insert(self.name, rows, SqliteTable, sqlite_abort~)
  // A trigger or an inherited IGNORE policy can skip rows. Reject partial
  // success; the transaction also undoes partial writes on a step error.
  let expected = rows.length().to_int64()
  conn.transaction(fn(c) -> Int64 raise {
    let stmt = c.prepare(sql.text)
    defer stmt.finalize()
    stmt.execute(sql.params)
    let count = c.changes()
    guard count == expected else {
      raise DbError::Step("insert_many did not insert every row")
    }
    count
  }) catch {
    DbError::_ as e => raise e
    _ => raise DbError::Step("insert_many transaction failed")
  }
}
