///|
/// Decode a bound query expected to return zero or one row. Empty results
/// return None. Multiple rows raise Decode before calling the row decoder;
/// a rejected single row also raises Decode. Reply processing finishes
/// before reporting either error and does not undo an executed write.
pub async fn[T : @db.RowDecoder] Conn::query_optional_typed(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> T? raise PgError {
  let mut first : @db.Row? = None
  let mut multiple = false
  self.visit_rows_request(extended_request(sql, params), row => {
    if first is None {
      first = Some(row)
    } else {
      multiple = true
    }
  })
  guard !multiple else { raise Decode("expected_at_most_one_result_row") }
  match first {
    None => None
    Some(row) =>
      match @db.RowDecoder::decode(row) {
        Some(value) => Some(value)
        None => raise Decode("result_row=1")
      }
  }
}
