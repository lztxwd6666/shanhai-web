///|
/// Insert a nonempty batch atomically in one transaction, returning the number
/// of inserted rows. Every row must use the same declared ordered columns;
/// MySQL strict mode rejects conflicting/partial writes.
pub fn[T] Table::insert_many(
  self : Table[T],
  conn : Conn,
  rows : Array[Array[(String, @db.Value)]],
) -> Int64 raise MysqlError {
  self.insert_batch(conn, rows)
}

///|
/// Strict batch insert alias. MySQL has no per-statement OR ABORT modifier;
/// the transaction rollback and exact affected-row check provide atomicity.
pub fn[T] Table::insert_many_strict(
  self : Table[T],
  conn : Conn,
  rows : Array[Array[(String, @db.Value)]],
) -> Int64 raise MysqlError {
  self.insert_batch(conn, rows)
}

///|
fn[T] Table::insert_batch(
  self : Table[T],
  conn : Conn,
  rows : Array[Array[(String, @db.Value)]],
) -> Int64 raise MysqlError {
  for row in rows {
    self.check_assignments(row)
  }
  let sql = @db.Insert::batch_sql(self.name, rows) catch {
    error => raise mysql_builder_error(error)
  }
  let expected = rows.length().to_int64()
  conn.transaction(tx => {
    let affected = tx.execute_values(sql.text, sql.params)
    guard affected == expected else {
      raise mysql_invalid("insert_many did not insert every row")
    }
    affected
  }) catch {
    MysqlError::_ as error => raise error
    error => raise MysqlError::Query(error.to_string())
  }
}

///|
/// Apply distinct integer-key updates in order, returning the affected count.
/// Missing keys fail the batch. Assigning identical values can report zero on
/// MySQL because affected rows count changed rows, not matched rows.
pub fn[T] Table::update_many(
  self : Table[T],
  conn : Conn,
  rows : Array[(Int64, Array[(String, @db.Value)])],
) -> Int64 raise MysqlError {
  for (_, changes) in rows {
    self.check_assignments(changes)
  }
  let batch = self.render_update_many(rows)
  conn.transaction(tx => {
    for sql in batch {
      let affected = tx.execute_values(sql.text, sql.params)
      guard affected == 1L else {
        raise mysql_invalid("update_many expected one row per key")
      }
    }
    batch.length().to_int64()
  }) catch {
    MysqlError::_ as error => raise error
    error => raise MysqlError::Query(error.to_string())
  }
}

///|
/// Insert by the declared key or apply the explicit conflict action using
/// MySQL's `ON DUPLICATE KEY UPDATE`. Returns the server affected-row count.
pub fn[T] Table::upsert(
  self : Table[T],
  conn : Conn,
  values : Array[(String, @db.Value)],
  action~ : @db.OnConflict,
) -> Int64 raise MysqlError {
  self.check_assignments(values)
  guard !values.is_empty() else {
    raise mysql_invalid("upsert requires nonempty values")
  }
  let columns = values.map(entry => entry.0)
  let params = values.map(entry => entry.1)
  let mut key_found = false
  for (column, value) in values {
    if column == self.id_column {
      guard value is @db.Null else {
        guard value is @db.Real(n) && n.is_nan() else {
          key_found = true
          continue
        }
        raise mysql_invalid("upsert key cannot be NaN")
      }
      raise mysql_invalid("upsert requires a non-NULL key")
    }
  }
  guard key_found else { raise mysql_invalid("upsert requires a non-NULL key") }
  let clause = match action {
    @db.DoNothing => self.id_column + " = " + self.id_column
    @db.UpdateColumns(updates) => {
      guard !updates.is_empty() else {
        raise mysql_invalid("upsert needs update columns or DoNothing")
      }
      let seen = Map([])
      for update in updates {
        guard @db.is_valid_identifier(update) && !update.contains(".") else {
          raise mysql_invalid("not a plain SQL identifier: " + update)
        }
        guard !seen.contains(update) &&
          update != self.id_column &&
          self.writable.contains(update) &&
          columns.contains(update) else {
          raise mysql_invalid(
            "upsert requires an inserted non-key column: " + update,
          )
        }
        seen.set(update, ())
      }
      updates.map(column => column + " = VALUES(" + column + ")").join(", ")
    }
  }
  let placeholders = columns.map(_ => "?").join(", ")
  let sql = "INSERT INTO " +
    self.name +
    " (" +
    columns.join(", ") +
    ") VALUES (" +
    placeholders +
    ") ON DUPLICATE KEY UPDATE " +
    clause
  conn.execute_values(sql, params)
}

///|
fn[T] Table::render_update_many(
  self : Table[T],
  rows : Array[(Int64, Array[(String, @db.Value)])],
) -> Array[@db.Sql] raise MysqlError {
  guard !rows.is_empty() else {
    raise mysql_invalid("update_many requires nonempty rows")
  }
  let (_, first) = rows[0]
  let columns = first.map(entry => entry.0)
  let seen : Set[Int64] = Set([])
  let statements = []
  for (id, changes) in rows {
    guard !seen.contains(id) else {
      raise mysql_invalid("update_many requires distinct keys")
    }
    seen.insert(id)
    guard changes.length() == columns.length() else {
      raise mysql_invalid("update_many rows have different lengths")
    }
    let mut update = @db.Update::new(self.name)
    for i, entry in changes {
      guard entry.0 == columns[i] else {
        raise mysql_invalid("update_many requires identical ordered columns")
      }
      guard entry.0 != self.id_column else {
        raise mysql_invalid("update_many cannot assign the key: " + entry.0)
      }
      update = update.set(entry.0, entry.1)
    }
    update = update.where_eq(self.id_column, @db.Integer(id))
    let sql = update.to_sql() catch {
      error => raise mysql_builder_error(error)
    }
    statements.push(sql)
  }
  statements
}
