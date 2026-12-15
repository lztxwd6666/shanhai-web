///|
/// Replace the full projection with nonempty (source, output label) pairs.
/// Sources may be qualified. Labels are bare and unique ignoring ASCII case.
/// Quoted labels preserve their spelling on SQLite and PostgreSQL. A
/// PostgreSQL (Dollar) label can be at most 63 ASCII bytes.
/// Use columns to restore the ordinary projection. Not supported with group_by.
pub fn Select::columns_as(
  self : Select,
  fields : Array[(String, String)],
) -> Select {
  { ..self, columns: [], aliased_columns: Some(fields.copy()), }
}

///|
fn check_projection_aliases(
  fields : Array[(String, String)],
  style : Placeholder,
) -> Unit raise DbError {
  guard !fields.is_empty() else {
    raise DbError::Invalid("columns_as requires at least one column")
  }
  let seen = Map([])
  for (source, label) in fields {
    check_identifier(source)
    check_column_name(label)
    guard !(style is Dollar) || label.length() <= 63 else {
      raise DbError::Invalid(
        "PostgreSQL output label exceeds 63 bytes: " + label,
      )
    }
    let key = label.to_lower()
    guard !seen.contains(key) else {
      raise DbError::Invalid("duplicate output label: " + label)
    }
    seen.set(key, ())
  }
}

///|
fn Render::project_aliases(
  self : Render,
  fields : Array[(String, String)],
) -> Unit {
  for i, (source, label) in fields {
    if i > 0 {
      self.write(", ")
    }
    self.write(source)
    self.write(" AS ")
    self.output_label(label)
  }
}

///|
/// Only validated ASCII labels reach this point. Quoting preserves case.
fn Render::output_label(self : Render, label : String) -> Unit {
  self.write("\"")
  self.write(label)
  self.write("\"")
}
