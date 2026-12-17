///|
/// Bind values to this reusable statement and return the command's affected
/// row count, using the same semantics as Conn::execute_params. Rows from
/// RETURNING are drained and discarded. Use query_rows to retain them.
pub async fn PreparedQuery::execute(
  self : PreparedQuery,
  params : Array[Param],
) -> Int32 raise PgError {
  self.owner.affected(self.request(params, binary=false))
}
