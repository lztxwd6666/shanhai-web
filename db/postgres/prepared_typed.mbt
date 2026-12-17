///|
/// Reuse this statement with bound values and the same row decoder as
/// Conn::query_typed. The server reply is drained before decoding; a decoder
/// rejection returns no partial list and does not undo an executed write.
pub async fn[T : @db.RowDecoder] PreparedQuery::query_typed(
  self : PreparedQuery,
  params : Array[Param],
) -> Array[T] raise PgError {
  decode_query_rows(self.query_rows(params))
}
