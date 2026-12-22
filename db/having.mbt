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
priv enum HavingTest {
  Threshold(Comparison, Value)
  AggregateNull
  AggregateNotNull
}

///|
/// Filter grouped results by the exact name of a projected aggregate.
/// Multiple comparisons combine with AND; projection and source values bind
/// before HAVING values, including any repeated conditional measure filter.
/// Scalar aggregate queries require Dollar (PostgreSQL) placeholder style;
/// Question style requires `group_by` because SQLite rejects HAVING without it.
pub fn Select::having(
  self : Select,
  label : String,
  comparison : Comparison,
  value : Value,
) -> Select {
  self.add_having_test(label, Threshold(comparison, value))
}

///|
/// Keep results for which the named aggregate is SQL NULL. The label must
/// exactly match a declared aggregate. This does not filter input rows.
pub fn Select::having_null(self : Select, label : String) -> Select {
  self.add_having_test(label, AggregateNull)
}

///|
/// Keep results for which the named aggregate is not SQL NULL. A computed
/// zero is not NULL. The label must exactly match a declared aggregate.
pub fn Select::having_not_null(self : Select, label : String) -> Select {
  self.add_having_test(label, AggregateNotNull)
}

///|
fn Select::add_having_test(
  self : Select,
  label : String,
  check : HavingTest,
) -> Select {
  { ..self, having_terms: append(self.having_terms, (label, check)), }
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
  guard self.grouping is Some(group) && (!group.scalar || r.style is Dollar) else {
    raise DbError::Invalid(
      "HAVING on a scalar aggregate requires Dollar style; Question style requires group_by",
    )
  }
  let declared = Map([])
  for (label, aggregate) in group.aggregates {
    declared.set(label, aggregate)
  }
  r.write(" HAVING ")
  for i, (label, check) in self.having_terms {
    guard declared.get(label) is Some(aggregate) else {
      raise DbError::Invalid("unknown aggregate: " + label)
    }
    if check is Threshold(_, value) {
      check_having_value(aggregate.value_kind(), value)
    }
    if i > 0 {
      r.write(" AND ")
    }
    // PostgreSQL does not resolve output aliases here. SQLite can instead
    // resolve a colliding input column, silently filtering the wrong groups.
    r.measure(aggregate)
    match check {
      Threshold(comparison, value) => {
        r.write(comparison.operator())
        r.param(value)
      }
      AggregateNull => r.write(" IS NULL")
      AggregateNotNull => r.write(" IS NOT NULL")
    }
  }
}
