///|
/// A reusable Boolean expression over existing predicates. Constructors
/// snapshot their inputs, so editing a list cannot change an earlier query.
pub struct Filter {
  priv condition : Condition
}

///|
/// Wrap one comparison or NULL test.
pub fn Filter::pred(predicate : Predicate) -> Filter {
  let snapshot = match predicate {
    In(column, values) => Predicate::In(column, values.copy())
    _ => predicate
  }
  { condition: predicate_to_condition(snapshot), }
}

///|
/// Require all children. An empty group is invalid when rendered.
pub fn Filter::all(children : Array[Filter]) -> Filter {
  filter_group("AND", children.copy())
}

///|
/// Require at least one child. An empty group is invalid when rendered.
pub fn Filter::any(children : Array[Filter]) -> Filter {
  filter_group("OR", children.copy())
}

///|
/// Negate an expression using SQL's three-valued NULL semantics.
pub fn Filter::negate(self : Filter) -> Filter {
  filter_group("NOT", [self])
}

///|
fn filter_group(op : String, children : Array[Filter]) -> Filter {
  { condition: { column: "", op, values: [], children: Some(children), }, }
}

///|
/// Require this expression in addition to all earlier filters.
pub fn Select::where_filter(self : Select, filter : Filter) -> Select {
  { ..self, conditions: append(self.conditions, filter.condition), }
}

///|
/// Require this expression in addition to all earlier update filters.
pub fn Update::where_filter(self : Update, filter : Filter) -> Update {
  { ..self, conditions: append(self.conditions, filter.condition), }
}

///|
/// Require this expression in addition to all earlier delete filters.
pub fn Delete::where_filter(self : Delete, filter : Filter) -> Delete {
  { ..self, conditions: append(self.conditions, filter.condition), }
}

///|
let max_filter_depth = 32

///|
let max_filter_terms = 1024

///|
/// Count expanded children, not distinct objects: the same subtree can be
/// reused in many branches. An empty group must never drop a write guard.
fn Render::filter_group(
  self : Render,
  op : String,
  children : Array[Filter],
  depth : Int32,
) -> Unit raise DbError {
  guard !children.is_empty() else {
    raise DbError::Invalid("empty filter group")
  }
  guard depth < max_filter_depth && children.length() <= self.filter_terms_left else {
    raise DbError::Invalid("filter too complex")
  }
  self.filter_terms_left = self.filter_terms_left - children.length()
  if op == "NOT" {
    self.write("NOT ")
  }
  self.write("(")
  for i, child in children {
    if i > 0 {
      self.write(if op == "OR" { " OR " } else { " AND " })
    }
    self.condition(child.condition, depth=depth + 1)
  }
  self.write(")")
}
