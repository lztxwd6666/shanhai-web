///|
/// Append a sort by an exact projected label: a columns_as alias, a grouped
/// aggregate alias, or the final segment of a projected grouping key.
/// Grouped sorting preserves the database's usual result names. Do not mix
/// with order_by. Counts validate the sort but omit it and pagination.
pub fn Select::order_by_output(
  self : Select,
  label : String,
  direction : Direction,
) -> Select {
  { ..self, output_order: append(self.output_order, (label, direction, None)), }
}

///|
/// Sort an exact output label or projected grouping key with explicit NULL
/// placement (SQLite 3.30+ and PostgreSQL). May mix with order_by_output.
/// Each sort keeps its own NULL placement; counts validate but omit ordering.
pub fn Select::order_by_output_nulls(
  self : Select,
  label : String,
  direction : Direction,
  nulls_first~ : Bool,
) -> Select {
  {
    ..self,
    output_order: append(
      self.output_order,
      (label, direction, Some(nulls_first)),
    ),
  }
}

///|
priv enum OutputSortKey {
  QuotedLabel(String)
  Position(Int32)
}

///|
fn Select::resolve_output_order(
  self : Select,
) -> Array[(OutputSortKey, Direction, Bool?)] raise DbError {
  guard !self.output_order.is_empty() else { return [] }
  guard self.order.is_empty() else {
    raise DbError::Invalid("cannot mix order_by and order_by_output")
  }
  let labels : Map[String, OutputSortKey] = Map([])
  match (self.grouping, self.aliased_columns) {
    (Some(group), None) => {
      // Use the projected position, not the name the backend assigns to
      // an unquoted aggregate alias or a qualified source column.
      let keys = group.projected_keys(self.columns)
      for i, key in keys {
        labels.set(group_key_label(key), Position(i + 1))
      }
      for i, (label, _) in group.aggregates {
        labels.set(label, Position(keys.length() + i + 1))
      }
    }
    (None, Some(fields)) =>
      for (_, label) in fields {
        labels.set(label, QuotedLabel(label))
      }
    _ =>
      raise DbError::Invalid("order_by_output requires columns_as or group_by")
  }
  let order = []
  for (label, direction, nulls_first) in self.output_order {
    guard labels.get(label) is Some(key) else {
      raise DbError::Invalid("unknown output label: " + label)
    }
    order.push((key, direction, nulls_first))
  }
  order
}

///|
/// Only projection-derived positions and aliases reach this point.
fn Render::render_output_order(
  self : Render,
  order : Array[(OutputSortKey, Direction, Bool?)],
) -> Unit {
  self.write(" ORDER BY ")
  for i, (key, direction, nulls_first) in order {
    if i > 0 {
      self.write(", ")
    }
    match key {
      QuotedLabel(label) => self.output_label(label)
      Position(n) => self.write(n.to_string())
    }
    self.order_direction(direction)
    if nulls_first is Some(first) {
      self.order_nulls(first)
    }
  }
}

///|
fn Render::order_direction(self : Render, direction : Direction) -> Unit {
  match direction {
    Asc => self.write(" ASC")
    Desc => self.write(" DESC")
  }
}

///|
fn Render::order_nulls(self : Render, first : Bool) -> Unit {
  self.write(if first { " NULLS FIRST" } else { " NULLS LAST" })
}
