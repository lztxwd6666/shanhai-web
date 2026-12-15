///|
fn Insert::render_insert(
  self : Insert,
  style : Placeholder,
  conflict? : (String, OnConflict),
) -> Sql raise DbError {
  if self.use_default_values {
    if self.columns.length() > 0 || self.rows.length() > 0 {
      raise DbError::Invalid("default values cannot be combined with columns")
    }
  } else {
    if self.columns.length() == 0 {
      raise DbError::Invalid("insert has no columns")
    }
    if self.rows.length() == 0 {
      raise DbError::Invalid("insert has no rows")
    }
  }
  let r = Render::new(style)
  check_identifier(self.table)
  if conflict is Some(_) && style is Question {
    // Do not let a secondary UNIQUE constraint silently REPLACE another row.
    r.write("INSERT OR ABORT INTO ")
  } else {
    r.write("INSERT INTO ")
  }
  r.write(self.table)
  if conflict is Some(_) {
    // Keep excluded.column unambiguous even for a table named excluded.
    r.write(" AS upsert_target")
  }
  if self.use_default_values {
    r.write(" DEFAULT VALUES")
  } else {
    self.render_insert_values(r)
  }
  if conflict is Some((key, action)) {
    r.on_conflict(key, action)
  }
  self.render_returning(r)
  r.finish()
}

///|
fn Insert::render_insert_values(
  self : Insert,
  r : Render,
) -> Unit raise DbError {
  r.write(" (")
  let seen = Map([])
  for i in 0..<self.columns.length() {
    if i > 0 {
      r.write(", ")
    }
    check_write_target(self.columns[i], seen)
    r.write(self.columns[i])
  }
  r.write(") VALUES ")
  for row_i in 0..<self.rows.length() {
    if row_i > 0 {
      r.write(", ")
    }
    let row = self.rows[row_i]
    if row.length() != self.columns.length() {
      raise DbError::Invalid("row does not match the column count")
    }
    r.write("(")
    for i in 0..<row.length() {
      if i > 0 {
        r.write(", ")
      }
      r.param(row[i])
    }
    r.write(")")
  }
}

///|
fn Insert::render_returning(self : Insert, r : Render) -> Unit raise DbError {
  if self.returning.length() > 0 {
    r.write(" RETURNING ")
    for i in 0..<self.returning.length() {
      if i > 0 {
        r.write(", ")
      }
      check_identifier(self.returning[i])
      r.write(self.returning[i])
    }
  }
}
