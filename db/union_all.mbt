///|
/// Concatenate two selections without dropping duplicate rows. Each branch
/// must use columns_as with the same output labels in the same order and
/// compatible SQL types. Branch sorting and paging remain branch-local.
/// Optional outer ordering uses exact output labels, not source columns.
pub fn Select::union_all_sql(
  self : Select,
  other : Select,
  order~ : Array[(String, Direction)] = [],
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  guard self.aliased_columns is Some(left) &&
    other.aliased_columns is Some(right) &&
    left.length() == right.length() else {
    raise DbError::Invalid("union_all requires matching explicit projections")
  }
  for i, item in left {
    guard item.1 == right[i].1 else {
      raise DbError::Invalid("union_all requires matching output labels")
    }
  }
  let r = Render::new(Shared(style))
  r.write("SELECT * FROM (")
  self.render_select(r)
  r.write(") AS union_left UNION ALL SELECT * FROM (")
  other.render_select(r)
  r.write(") AS union_right")
  r.union_order(left, order)
  r.finish()
}

///|
fn Render::union_order(
  self : Render,
  fields : Array[(String, String)],
  order : Array[(String, Direction)],
) -> Unit raise DbError {
  let positions = Map([])
  for i, item in fields {
    positions.set(item.1, i + 1)
  }
  for i, (label, direction) in order {
    guard positions.get(label) is Some(position) else {
      raise DbError::Invalid("unknown union_all output label: " + label)
    }
    self.write(if i == 0 { " ORDER BY " } else { ", " })
    self.write(position.to_string())
    self.order_direction(direction)
  }
}
