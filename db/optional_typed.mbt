///|
/// Decode a prepared result expected to have zero or one row. This checks
/// cardinality before calling the row decoder and resets the statement even
/// when it raises. Use one_typed to take the first row without that check.
/// Malformed SQLite TEXT raises Decode before invoking the row decoder.
/// A Decode error does not undo an executed write.
pub fn[T : RowDecoder] Statement::optional_typed(
  self : Statement,
  values : Array[Value],
) -> T? raise DbError {
  let row = self.optional_row(values)
  match row {
    None => None
    Some(row) =>
      match RowDecoder::decode(row) {
        Some(decoded) => Some(decoded)
        None => raise DbError::Decode("result_row=1")
      }
  }
}

///|
fn Statement::optional_row(
  self : Statement,
  values : Array[Value],
) -> Row? raise DbError {
  errdefer reset_quietly(self)
  self.bind_for_run(values)
  let row = match self.step() {
    StepResult::Done => None
    StepResult::Row => {
      let first = self.checked_row()
      // Inspect one more row without materializing it or the rest.
      guard self.step() is StepResult::Done else {
        raise DbError::Decode("expected_at_most_one_result_row")
      }
      Some(first)
    }
  }
  self.reset()
  row
}
