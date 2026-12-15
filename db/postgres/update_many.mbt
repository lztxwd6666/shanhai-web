///|
/// Apply distinct integer-key updates in order, returning the affected count.
/// Each bound UPDATE must affect exactly one row. A failure rolls back the
/// batch, using a savepoint inside an existing transaction.
pub async fn[T] PgTable::update_many(
  self : PgTable[T],
  conn : Conn,
  rows : Array[(Int64, Array[(String, @db.Value)])],
) -> Int32 raise PgError {
  if !rows.is_empty() {
    self.check_assignments(rows[0].1)
  }
  // Snapshot all parameters before the first suspension.
  let batch = @db.Update::batch_sql(
    self.name,
    rows,
    id_column=self.id_column,
    style=@db.Dollar,
  ) catch {
    e => raise Invalid(e.to_string())
  }
  conn.transaction(async fn(c) {
    for sql in batch {
      let count = c.execute_params(sql.text, params_of(sql.params))
      guard count == 1 else {
        raise PgError::Invalid("update_many expected one row per key")
      }
    }
    batch.length()
  }) catch {
    PgError::_ as e => raise e
    _ => raise Io("update_many transaction failed")
  }
}
