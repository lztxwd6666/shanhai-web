///|
/// Update by the declared key and decode the returned row.
/// Multiple rows or a decoder rejection roll back the write. No returned
/// row gives None; inside a transaction this uses a savepoint.
pub async fn[T] PgTable::update_get(
  self : PgTable[T],
  conn : Conn,
  id : @db.Value,
  values : Array[(String, @db.Value)],
) -> T? raise PgError {
  self.check_assignments(values)
  let sql = @db.Update::key_returning_sql(
    self.name,
    self.id_column,
    id,
    values,
    self.columns,
    style=@db.Dollar,
  ) catch {
    e => raise Invalid(e.to_string())
  }
  self.read_key_write(conn, sql)
}

///|
async fn[T] PgTable::read_key_write(
  self : PgTable[T],
  conn : Conn,
  sql : @db.Sql,
  missing_row? : String,
) -> T? raise PgError {
  guard sql.params.length() <= 65535 else {
    raise Invalid("PostgreSQL allows at most 65535 parameters")
  }
  let params = params_of(sql.params)
  conn.transaction(async fn(c) {
    let rows = c.query_rows(sql.text, params)
    guard !rows.is_empty() else {
      if missing_row is Some(message) {
        raise Decode(message)
      }
      return None
    }
    guard rows.length() == 1 else {
      raise Invalid("keyed write returned multiple rows")
    }
    guard (self.decode)(rows[0]) is Some(value) else {
      raise Decode("row did not decode for " + self.name)
    }
    Some(value)
  }) catch {
    PgError::_ as e => raise e
    _ => raise Io("keyed write transaction failed")
  }
}
