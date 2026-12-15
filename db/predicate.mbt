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
