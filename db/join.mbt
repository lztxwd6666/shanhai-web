///|
priv enum JoinKind {
  Inner
  Left
}

///|
priv struct Join {
  kind : JoinKind
  table : String
  left : String
  right : String
}

///|
/// Match rows on one column equality. The left reference names an existing
/// table and the right names the new table, both in table.column form.
pub fn Select::inner_join(
  self : Select,
  table : String,
  left : String,
  right : String,
) -> Select {
  { ..self, joins: append(self.joins, { kind: Inner, table, left, right, }), }
}

///|
/// Keep unmatched left rows with NULLs for the joined table's columns.
/// Use table.column references, just as for inner_join.
pub fn Select::left_join(
  self : Select,
  table : String,
  left : String,
  right : String,
) -> Select {
  { ..self, joins: append(self.joins, { kind: Left, table, left, right, }), }
}

///|
/// Use the visible table name rather than its optional schema prefix.
/// Distinct schemas do not make two same-named relations unambiguous.
fn join_table_name(table : String) -> String raise DbError {
  check_identifier(table)
  let parts = table.split(".").collect()
  guard parts.length() <= 2 else {
    raise DbError::Invalid("expected table or schema.table: " + table)
  }
  parts[parts.length() - 1].to_owned().to_lower()
}

///|
fn join_qualifier(column : String) -> String raise DbError {
  check_identifier(column)
  let parts = column.split(".").collect()
  guard parts.length() == 2 else {
    raise DbError::Invalid("join requires table.column: " + column)
  }
  parts[0].to_owned().to_lower()
}

///|
/// A count must see the very same joined rows as the page query.
fn Select::render_source(self : Select, r : Render) -> Unit raise DbError {
  check_identifier(self.table)
  r.write(self.table)
  self.render_joins(r)
  r.conditions(self.conditions)
}

///|
fn Select::render_joins(self : Select, r : Render) -> Unit raise DbError {
  if self.joins.is_empty() {
    return
  }
  let seen = Map([])
  seen.set(join_table_name(self.table), ())
  for join in self.joins {
    let name = join_table_name(join.table)
    guard !seen.contains(name) else {
      raise DbError::Invalid("duplicate joined table name: " + join.table)
    }
    guard seen.contains(join_qualifier(join.left)) &&
      join_qualifier(join.right) == name else {
      raise DbError::Invalid(
        "join must connect an existing table to the new one",
      )
    }
    seen.set(name, ())
    match join.kind {
      Inner => r.write(" INNER JOIN ")
      Left => r.write(" LEFT JOIN ")
    }
    r.write(join.table)
    r.write(" ON ")
    r.write(join.left)
    r.write(" = ")
    r.write(join.right)
  }
}
