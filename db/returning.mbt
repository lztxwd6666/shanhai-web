///|
/// Return one column of each updated row (SQLite 3.35+ or PostgreSQL).
pub fn Update::returning(self : Update, column : String) -> Update {
  self.returning_columns([column])
}

///|
/// Return these bare column names after the update. Replaces any earlier
/// list. An empty list removes the RETURNING clause.
pub fn Update::returning_columns(
  self : Update,
  columns : Array[String],
) -> Update {
  { ..self, returned: columns.copy(), }
}

///|
/// Return one column of each deleted row (SQLite 3.35+ or PostgreSQL).
pub fn Delete::returning(self : Delete, column : String) -> Delete {
  self.returning_columns([column])
}

///|
/// Return these bare column names from the deleted rows. Replaces any
/// earlier list. An empty list removes the RETURNING clause.
pub fn Delete::returning_columns(
  self : Delete,
  columns : Array[String],
) -> Delete {
  { ..self, returned: columns.copy(), }
}

///|
/// Keep the INSERT builder's existing qualified-reference behavior. New
/// UPDATE and DELETE results accept bare columns only.
fn Render::returning(
  self : Render,
  columns : Array[String],
  allow_qualified~ : Bool = false,
) -> Unit raise DbError {
  if columns.is_empty() {
    return
  }
  self.write(" RETURNING ")
  for i, column in columns {
    if i > 0 {
      self.write(", ")
    }
    if allow_qualified {
      check_identifier(column)
    } else {
      check_column_name(column)
    }
    self.write(column)
  }
}
