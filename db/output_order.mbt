///|
/// Append a sort by an exact label declared by columns_as. Output labels
/// may be mixed case or reserved words. Do not mix with order_by. Counts
/// validate the output order but still ignore it and pagination.
pub fn Select::order_by_output(
  self : Select,
  label : String,
  direction : Direction,
) -> Select {
  { ..self, output_order: append(self.output_order, (label, direction)), }
}

///|
fn Select::check_output_order(self : Select) -> Unit raise DbError {
  guard !self.output_order.is_empty() else { return }
  guard self.order.is_empty() else {
    raise DbError::Invalid("cannot mix order_by and order_by_output")
  }
  guard self.aliased_columns is Some(fields) && self.grouping is None else {
    raise DbError::Invalid(
      "order_by_output requires columns_as without group_by",
    )
  }
  let labels = Map([])
  for (_, label) in fields {
    labels.set(label, ())
  }
  for (label, _) in self.output_order {
    guard labels.contains(label) else {
      raise DbError::Invalid("unknown output label: " + label)
    }
  }
}

///|
/// Shape validation precedes rendering; these labels use the same quoting
/// as the projection. This path never emits caller-provided expressions.
fn Render::render_output_order(
  self : Render,
  order : Array[(String, Direction)],
) -> Unit {
  self.write(" ORDER BY ")
  for i, (label, direction) in order {
    if i > 0 {
      self.write(", ")
    }
    self.output_label(label)
    self.order_direction(direction)
  }
}

///|
fn Render::order_direction(self : Render, direction : Direction) -> Unit {
  match direction {
    Asc => self.write(" ASC")
    Desc => self.write(" DESC")
  }
}
