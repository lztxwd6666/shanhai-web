///|
/// Insert a nonempty batch atomically, returning the number of inserted rows.
/// Every row must use the same declared, ordered names. At most 65,535
/// parameter values fit in one PostgreSQL Bind message.
pub async fn[T] PgTable::insert_many(
  self : PgTable[T],
  conn : Conn,
  rows : Array[Array[(String, @db.Value)]],
) -> Int32 raise PgError {
  if !rows.is_empty() {
    self.check_assignments(rows[0])
  }
  let sql = @db.Insert::batch_sql(self.name, rows, style=@db.Dollar) catch {
    e => raise Invalid(e.to_string())
  }
  // Capture both the data and the count before the first suspension. A
  // savepoint keeps a failed batch from poisoning its caller's transaction.
  let expected = rows.length()
  conn.transaction(async fn(c) {
    let count = c.execute_params(sql.text, params_of(sql.params))
    guard count == expected else {
      raise PgError::Invalid("insert_many did not insert every row")
    }
    count
  }) catch {
    PgError::_ as e => raise e
    _ => raise Io("insert_many transaction failed")
  }
}
