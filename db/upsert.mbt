///|
/// What to do when an upsert's explicit key already exists.
pub(all) enum OnConflict {
  /// Keep the existing row and report zero affected rows.
  DoNothing
  /// Copy these non-key columns from the proposed row.
  UpdateColumns(Array[String])
}

///|
/// Render a single-row UPSERT for SQLite (Question) or PostgreSQL (Dollar).
/// The key must be supplied and non-NULL. Every selected update must also
/// be present in the insert, using the same spelling. No raw expressions.
pub fn Insert::upsert_sql(
  table : String,
  values : Array[(String, Value)],
  id_column~ : String,
  action~ : OnConflict,
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  render_upsert(table, values, id_column, action, Shared(style))
}

///|
fn render_upsert(
  table : String,
  values : Array[(String, Value)],
  id_column : String,
  action : OnConflict,
  mode : RenderMode,
) -> Sql raise DbError {
  check_column_name(id_column)
  let fields = Map([])
  let columns = []
  let params = []
  for (column, value) in values {
    fields.set(column, value)
    columns.push(column)
    params.push(value)
  }
  match fields.get(id_column) {
    None | Some(Null) =>
      raise DbError::Invalid("upsert requires a non-NULL key")
    // SQLite converts a NaN bind to NULL, which could generate a rowid.
    Some(Real(n)) if n.is_nan() =>
      raise DbError::Invalid("upsert key cannot be NaN")
    _ => ()
  }
  if action is UpdateColumns(updates) {
    guard !updates.is_empty() else {
      raise DbError::Invalid("upsert needs update columns or DoNothing")
    }
    let seen = Map([])
    for column in updates {
      check_write_target(column, seen)
      guard column != id_column && fields.contains(column) else {
        raise DbError::Invalid(
          "upsert requires an inserted non-key column: " + column,
        )
      }
    }
  }
  Insert::new(table)
  .set(columns, params)
  .render_insert(mode, conflict=(id_column, action))
}

///|
fn Render::on_conflict(
  self : Render,
  key : String,
  action : OnConflict,
) -> Unit {
  self.write(" ON CONFLICT (")
  self.name(key)
  self.write(") DO ")
  match action {
    DoNothing => self.write("NOTHING")
    UpdateColumns(updates) => {
      self.write("UPDATE SET ")
      for i, column in updates {
        if i > 0 {
          self.write(", ")
        }
        self.name(column)
        self.write(" = excluded.")
        self.name(column)
      }
    }
  }
}

///|
/// Insert by the declared id_column or apply the explicit conflict action.
/// Return the affected count, not a generated key. Requires SQLite 3.24+.
pub fn[T] Table::upsert(
  self : Table[T],
  conn : Conn,
  values : Array[(String, Value)],
  action~ : OnConflict,
) -> Int64 raise DbError {
  self.check_assignments(values)
  let sql = render_upsert(
    self.name,
    values,
    self.id_column,
    action,
    SqliteTable,
  )
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.execute(sql.params)
  conn.changes()
}
