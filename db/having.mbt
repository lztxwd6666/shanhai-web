///|
/// One of the six comparisons supported by Select::having.
pub(all) enum Comparison {
  Equal
  NotEqual
  GreaterThan
  AtLeast
  LessThan
  AtMost
}

///|
/// Filter grouped results by the exact name of a projected aggregate.
/// Multiple comparisons combine with AND; WHERE values are bound first.
pub fn Select::having(
  self : Select,
  label : String,
  comparison : Comparison,
  value : Value,
) -> Select {
  {
    ..self,
    having_terms: append(self.having_terms, (label, comparison, value)),
  }
}

///|
fn Comparison::operator(self : Comparison) -> String {
  match self {
    Equal => " = "
    NotEqual => " <> "
    GreaterThan => " > "
    AtLeast => " >= "
    LessThan => " < "
    AtMost => " <= "
  }
}

///|
fn check_having_value(
  aggregate : Aggregate,
  value : Value,
) -> Unit raise DbError {
  match value {
    Null => raise DbError::Invalid("HAVING comparison cannot use NULL")
    Real(n) if !n.is_finite() =>
      raise DbError::Invalid("HAVING comparison requires a finite value")
    _ => ()
  }
  match aggregate {
    CountAll | Count(_) => {
      guard value is Integer(_) else {
        raise DbError::Invalid("COUNT comparison requires an integer")
      }
    }
    Sum(_) | Avg(_) => {
      guard value is Integer(_) || value is Real(_) else {
        raise DbError::Invalid("SUM or AVG comparison requires a number")
      }
    }
    Min(_) | Max(_) => ()
  }
}

///|
fn Select::render_having(self : Select, r : Render) -> Unit raise DbError {
  if self.having_terms.is_empty() {
    return
  }
  guard self.grouping is Some(group) else {
    raise DbError::Invalid("HAVING requires group_by")
  }
  let declared = Map([])
  for (label, aggregate) in group.aggregates {
    declared.set(label, aggregate)
  }
  r.write(" HAVING ")
  for i, (label, comparison, value) in self.having_terms {
    guard declared.get(label) is Some(aggregate) else {
      raise DbError::Invalid("unknown aggregate: " + label)
    }
    check_having_value(aggregate.value_kind(), value)
    if i > 0 {
      r.write(" AND ")
    }
    // PostgreSQL does not resolve output aliases here. SQLite can instead
    // resolve a colliding input column, silently filtering the wrong groups.
    r.measure(aggregate)
    r.write(comparison.operator())
    r.param(value)
  }
}
