///|
/// Render a key-guarded UPDATE with a nonempty RETURNING projection.
/// Question uses SQLite OR ABORT; Dollar uses PostgreSQL UPDATE and
/// requires a key column of at most 63 ASCII bytes.
/// Use update_get on a typed table to check and decode a single result.
pub fn Update::key_returning_sql(
  table : String,
  id_column : String,
  id : Value,
  values : Array[(String, Value)],
  columns : Array[String],
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  render_key_update(table, id_column, id, values, columns, Shared(style))
}

///|
fn render_key_update(
  table : String,
  id_column : String,
  id : Value,
  values : Array[(String, Value)],
  columns : Array[String],
  mode : RenderMode,
) -> Sql raise DbError {
  let style = mode.placeholder()
  check_returning_key(id_column, id, columns, style)
  let where_key = Update::new(table).where_eq(id_column, id)
  let update = { ..where_key, sets: values, }.returning_columns(columns)
  update.render_update(mode, sqlite_abort=style is Question)
}

///|
fn check_returning_key(
  id_column : String,
  id : Value,
  columns : Array[String],
  style : Placeholder,
) -> Unit raise DbError {
  check_column_name(id_column)
  // Bare identifiers have already been checked as ASCII.
  guard !(style is Dollar) || id_column.length() <= 63 else {
    raise DbError::Invalid(
      "PostgreSQL RETURNING key column exceeds 63 bytes: " + id_column,
    )
  }
  guard !columns.is_empty() else {
    raise DbError::Invalid("table has no columns to return")
  }
  match id {
    Null => raise DbError::Invalid("write requires a non-NULL key")
    Real(n) if n.is_nan() => raise DbError::Invalid("write key cannot be NaN")
    _ => ()
  }
}

///|
/// Update by the declared key and decode the returned row (SQLite 3.35+).
/// No returned row gives None. Multiple rows or a decoder rejection roll
/// back the write. Inside a transaction this uses a savepoint.
pub fn[T] Table::update_get(
  self : Table[T],
  conn : Conn,
  id : Value,
  values : Array[(String, Value)],
) -> T? raise DbError {
  self.check_assignments(values)
  let columns = self.columns.copy()
  let sql = render_key_update(
    self.name,
    self.id_column,
    id,
    values,
    columns,
    SqliteTable,
  )
  self.read_key_write(conn, { sql, columns, })
}

///|
/// Finish the statement and validate the one possible row before committing.
fn[T] Table::read_key_write(
  self : Table[T],
  conn : Conn,
  projected : ProjectedSql,
  missing_row? : String,
) -> T? raise DbError {
  let sql = projected.sql
  conn.transaction(fn(c) -> T? raise {
    let stmt = c.prepare(sql.text)
    defer stmt.finalize()
    stmt.bind(sql.params)
    guard stmt.step() is StepResult::Row else {
      if missing_row is Some(message) {
        raise DbError::Decode(message)
      }
      return None
    }
    let row = stmt.checked_row()
    guard stmt.step() is StepResult::Done else {
      raise DbError::Step("keyed write returned multiple rows")
    }
    guard (self.decode)(sqlite_projection_row(row, projected.columns))
      is Some(value) else {
      raise DbError::Decode("row did not decode for " + self.name)
    }
    Some(value)
  }) catch {
    DbError::_ as e => raise e
    _ => raise DbError::Step("keyed write transaction failed")
  }
}
