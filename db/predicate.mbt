///|
/// A typed condition shared by SELECT, UPDATE and DELETE. Use the same
/// predicate list to page over matching records and count the entire result.
///
/// Every value stays a parameter and every column a validated identifier.
/// Treat a `Predicate` as construct-and-pass data: a later version may add
/// variants. Use `IsNull` or `IsNotNull` for SQL null tests.
pub(all) enum Predicate {
  /// `column = ?`
  Eq(String, Value)
  /// `column <> ?`
  Ne(String, Value)
  /// `column > ?`
  Gt(String, Value)
  /// `column >= ?`
  Ge(String, Value)
  /// `column < ?`
  Lt(String, Value)
  /// `column <= ?`
  Le(String, Value)
  /// `column LIKE ?`
  Like(String, Value)
  /// `column IN (?, ?, ...)`. Builders and Filter::pred copy the values
  /// when capturing this predicate.
  In(String, Array[Value])
  /// `column IS NULL`
  IsNull(String)
  /// `column IS NOT NULL`
  IsNotNull(String)
}

///|
fn leaf(column : String, op : String, values : Array[Value]) -> Condition {
  { column, op, values, children: None, }
}

///|
/// Turn a predicate into the renderer's condition form.
///
/// `Condition` stays the one rendering carrier, so `Predicate` adds a
/// vocabulary without adding a second path from a value to SQL.
fn predicate_to_condition(predicate : Predicate) -> Condition {
  match predicate {
    Eq(column, value) => leaf(column, "=", [value])
    Ne(column, value) => leaf(column, "<>", [value])
    Gt(column, value) => leaf(column, ">", [value])
    Ge(column, value) => leaf(column, ">=", [value])
    Lt(column, value) => leaf(column, "<", [value])
    Le(column, value) => leaf(column, "<=", [value])
    Like(column, value) => leaf(column, "LIKE", [value])
    In(column, values) => leaf(column, "IN", values.copy())
    IsNull(column) => leaf(column, "IS NULL", [])
    IsNotNull(column) => leaf(column, "IS NOT NULL", [])
  }
}
