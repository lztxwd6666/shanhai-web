///|
/// One grouped projection. A source column is an identifier, not SQL.
pub(all) enum Aggregate {
  /// Count every row, including those with NULL values.
  CountAll
  /// Count non-NULL values of this column.
  Count(String)
  Sum(String)
  Avg(String)
  Min(String)
  Max(String)
}

///|
priv struct Grouping {
  keys : Array[String]
  scalar : Bool
  aggregates : Array[(String, Aggregate)]
}

///|
/// Group by these keys and append named aggregates. The default projection
/// includes all keys; an explicit projection may only select a subset of
/// them. Grouped queries cannot also request DISTINCT. With Dollar
/// placeholders, key names and aggregate aliases cannot exceed 63 bytes.
pub fn Select::group_by(
  self : Select,
  keys : Array[String],
  aggregates~ : Array[(String, Aggregate)],
) -> Select {
  let group = Grouping::{
    keys: keys.copy(),
    scalar: false,
    aggregates: aggregates.copy(),
  }
  { ..self, grouping: Some(group), }
}

///|
/// Project named aggregates over all matching rows, without GROUP BY.
/// An empty input still returns one row before HAVING and pagination:
/// COUNT is zero, and SUM, AVG, MIN and MAX return NULL.
pub fn Select::aggregate(
  self : Select,
  aggregates : Array[(String, Aggregate)],
) -> Select {
  let group = Grouping::{
    keys: [],
    scalar: true,
    aggregates: aggregates.copy(),
  }
  { ..self, grouping: Some(group), }
}

///|
fn group_key_label(key : String) -> String {
  match key.rev_find(".") {
    Some(dot) => key[dot + 1:].to_owned()
    None => key
  }
}

///|
fn Grouping::projected_keys(
  self : Grouping,
  columns : Array[String],
) -> Array[String] {
  if columns.is_empty() {
    self.keys
  } else {
    columns
  }
}

///|
/// Use the last segment of a qualified key when comparing output labels.
/// Require unique labels across both group keys and aggregate aliases.
fn Render::reserve_group_label(
  self : Render,
  labels : Map[String, Unit],
  label : String,
) -> Unit raise DbError {
  // Identifiers have already been checked as ASCII. PostgreSQL truncates
  // longer unquoted names by default, which can silently collapse labels.
  guard !(self.style is Dollar) || label.length() <= 63 else {
    raise DbError::Invalid(
      "PostgreSQL grouped result name exceeds 63 bytes: " + label,
    )
  }
  let name = label.to_lower()
  guard !labels.contains(name) else {
    raise DbError::Invalid("duplicate grouped result name: " + label)
  }
  labels.set(name, ())
}

///|
fn Grouping::projection(
  self : Grouping,
  r : Render,
  columns : Array[String],
) -> Unit raise DbError {
  guard (!self.keys.is_empty() || self.scalar) && !self.aggregates.is_empty() else {
    if self.scalar {
      raise DbError::Invalid("aggregate requires named aggregates")
    }
    raise DbError::Invalid("group_by requires keys and aggregates")
  }
  guard !self.scalar || columns.is_empty() else {
    raise DbError::Invalid("aggregate cannot project ordinary columns")
  }
  let labels = Map([])
  let available = Map([])
  for key in self.keys {
    check_identifier(key)
    r.reserve_group_label(labels, group_key_label(key))
    available.set(key, ())
  }
  let selected = self.projected_keys(columns)
  for column in selected {
    guard available.contains(column) else {
      raise DbError::Invalid("expected a unique grouping key: " + column)
    }
    available.remove(column)
  }
  r.write(selected.join(", "))
  for i, (label, aggregate) in self.aggregates {
    check_column_name(label)
    r.reserve_group_label(labels, label)
    if i > 0 || !selected.is_empty() {
      r.write(", ")
    }
    r.aggregate(aggregate)
    r.write(" AS ")
    r.write(label)
  }
}

///|
fn Render::aggregate(
  self : Render,
  aggregate : Aggregate,
) -> Unit raise DbError {
  let (op, column) = match aggregate {
    CountAll => {
      self.write("COUNT(*)")
      return
    }
    Count(name) => ("COUNT", name)
    Sum(name) => ("SUM", name)
    Avg(name) => ("AVG", name)
    Min(name) => ("MIN", name)
    Max(name) => ("MAX", name)
  }
  check_identifier(column)
  self.write(op)
  self.write("(")
  self.write(column)
  self.write(")")
}
