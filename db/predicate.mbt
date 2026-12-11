///|
/// A write-side predicate.
///
/// The read side already has ten `Select::where_*` builders. The write side
/// had only `where_eq`, which cannot express a soft delete
/// (`deleted_at IS NULL`), a range guard (`expires_at < ?`), or a
/// non-equality compare-and-set. `Predicate` is that missing vocabulary: a
/// small, closed set of operators a caller builds, hands to
/// `Update::where_pred` / `Delete::where_pred`, and never has to match on.
///
/// Every value is a parameter and every column is an identifier, so a
/// predicate cannot become SQL injection. Treat a `Predicate` as
/// construct-and-pass data: match on it with a wildcard branch, because a
/// later version may add variants.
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
  /// `column IN (?, ?, ...)`
  In(String, Array[Value])
  /// `column IS NULL`
  IsNull(String)
  /// `column IS NOT NULL`
  IsNotNull(String)
}

///|
/// Turn a predicate into the renderer's condition form.
///
/// `Condition` stays the one rendering carrier, so `Predicate` adds a
/// vocabulary without adding a second path from a value to SQL.
fn predicate_to_condition(predicate : Predicate) -> Condition {
  match predicate {
    Eq(column, value) => { column, op: "=", values: [value], }
    Ne(column, value) => { column, op: "<>", values: [value], }
    Gt(column, value) => { column, op: ">", values: [value], }
    Ge(column, value) => { column, op: ">=", values: [value], }
    Lt(column, value) => { column, op: "<", values: [value], }
    Le(column, value) => { column, op: "<=", values: [value], }
    Like(column, value) => { column, op: "LIKE", values: [value], }
    In(column, values) => { column, op: "IN", values, }
    IsNull(column) => { column, op: "IS NULL", values: [], }
    IsNotNull(column) => { column, op: "IS NOT NULL", values: [], }
  }
}
