///|
priv enum JoinKind {
  Inner
  Left
}

///|
priv struct Join {
  kind : JoinKind
  table : String
  role : String?
  left : String
  right : String
  on_filter : Filter?
}

///|
/// Start a select with a bare alias for the source table. Use that alias
/// instead of the physical table name in qualified references.
pub fn Select::from_as(table : String, role : String) -> Select {
  { ..Select::new(table), source_alias: Some(role), }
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
  self.add_join(Inner, table, left, right)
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
  self.add_join(Left, table, left, right)
}

///|
/// Match a table under a new bare alias. Use that alias in the right
/// reference and in later joins, including self-joins.
pub fn Select::inner_join_as(
  self : Select,
  table : String,
  role : String,
  left : String,
  right : String,
) -> Select {
  self.add_join(Inner, table, left, right, role~)
}

///|
/// Like inner_join_as, but keep unmatched rows with NULLs for this role.
pub fn Select::left_join_as(
  self : Select,
  table : String,
  role : String,
  left : String,
  right : String,
) -> Select {
  self.add_join(Left, table, left, right, role~)
}

///|
/// Keep left rows even when all matching rows fail the extra ON filter.
/// Qualify columns in the filter with visible aliases. ON values bind before
/// WHERE values, in join order. A WHERE filter instead removes result rows.
pub fn Select::left_join_as_filter(
  self : Select,
  table : String,
  role : String,
  left : String,
  right : String,
  filter : Filter,
) -> Select {
  self.add_join(Left, table, left, right, role~, on_filter=filter)
}

///|
fn Select::add_join(
  self : Select,
  kind : JoinKind,
  table : String,
  left : String,
  right : String,
  role? : String,
  on_filter? : Filter,
) -> Select {
  let join = Join::{ kind, table, role, left, right, on_filter, }
  { ..self, joins: append(self.joins, join), }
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
let max_join_alias_bytes = 63

///|
/// Aliases hide the incoming table name; they never bypass table validation.
fn Join::visible_name(self : Join) -> String raise DbError {
  let name = join_table_name(self.table)
  guard self.role is Some(role) else { return name }
  check_table_alias(role, "join")
  role.to_lower()
}

///|
fn check_table_alias(name : String, role : String) -> Unit raise DbError {
  guard name.length() <= max_join_alias_bytes && column_name_error(name) is None else {
    raise DbError::Invalid(
      "expected a bare " + role + " alias of at most 63 bytes",
    )
  }
}

///|
/// PostgreSQL normally truncates identifiers to 63 bytes. In an aliased
/// query, check collisions after truncation but match ON references in full.
/// Ordinary unaliased joins keep their existing identifier behavior.
fn join_key(name : String, aliased : Bool) -> String {
  if aliased && name.length() > max_join_alias_bytes {
    name[:max_join_alias_bytes].to_owned()
  } else {
    name
  }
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
  if self.source_alias is Some(role) {
    check_table_alias(role, "source")
    r.write(" AS ")
    r.write(role)
  }
  self.render_joins(r)
  r.conditions(self.conditions)
}

///|
fn Select::render_joins(self : Select, r : Render) -> Unit raise DbError {
  if self.joins.is_empty() {
    return
  }
  let aliased = self.source_alias is Some(_) ||
    self.joins.any(join => join.role is Some(_))
  let source = join_table_name(self.table)
  let base = self.source_alias.unwrap_or(source).to_lower()
  let seen = Map([])
  seen.set(join_key(base, aliased), base)
  for join in self.joins {
    let name = join.visible_name()
    let key = join_key(name, aliased)
    guard !seen.contains(key) else {
      raise DbError::Invalid(
        "duplicate joined table name: " + join.role.unwrap_or(join.table),
      )
    }
    let source = join_qualifier(join.left)
    guard seen.get(join_key(source, aliased)) == Some(source) &&
      join_qualifier(join.right) == name else {
      raise DbError::Invalid(
        "join must connect an existing table to the new one",
      )
    }
    seen.set(key, name)
    match join.kind {
      Inner => r.write(" INNER JOIN ")
      Left => r.write(" LEFT JOIN ")
    }
    r.write(join.table)
    if join.role is Some(role) {
      r.write(" AS ")
      r.write(role)
    }
    r.write(" ON ")
    r.write(join.left)
    r.write(" = ")
    r.write(join.right)
    if join.on_filter is Some(filter) {
      r.write(" AND (")
      r.condition(filter.condition)
      r.write(")")
    }
  }
}
