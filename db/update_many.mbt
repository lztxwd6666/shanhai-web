///|
/// Snapshot one guarded UPDATE per distinct integer key in input order.
/// Every row must supply the same ordered, nonempty non-key assignments.
/// Question emits SQLite UPDATE OR ABORT, Dollar emits PostgreSQL UPDATE.
/// Use the typed update_many methods for transactional execution.
pub fn Update::batch_sql(
  table : String,
  rows : Array[(Int64, Array[(String, Value)])],
  id_column~ : String,
  style~ : Placeholder = Question,
) -> Array[Sql] raise DbError {
  render_batch_update(table, rows, id_column, Shared(style))
}

///|
fn render_batch_update(
  table : String,
  rows : Array[(Int64, Array[(String, Value)])],
  id_column : String,
  mode : RenderMode,
) -> Array[Sql] raise DbError {
  let style = mode.placeholder()
  guard !rows.is_empty() else {
    raise DbError::Invalid("update_many requires nonempty rows")
  }
  let (first_id, sets) = rows[0]
  check_batch_update_columns(id_column, sets, style)
  let base = Update::new(table).where_eq(id_column, Integer(first_id))
  let update = { ..base, sets, }
  let first = update.render_update(mode, sqlite_abort=style is Question)
  let statements = [first]
  let seen = Map([])
  seen.set(first_id, ())
  for i in 1..<rows.length() {
    let (id, changes) = rows[i]
    guard !seen.contains(id) else {
      raise DbError::Invalid("update_many requires distinct keys")
    }
    seen.set(id, ())
    guard changes.length() == sets.length() else {
      raise DbError::Invalid("update_many rows have different lengths")
    }
    let params = []
    for j, entry in changes {
      guard entry.0 == sets[j].0 else {
        raise DbError::Invalid("update_many requires identical ordered columns")
      }
      params.push(entry.1)
    }
    params.push(Integer(id))
    statements.push({ text: first.text, params, })
  }
  statements
}

///|
/// Reserve one bind for the key. Avoid SQLite's implicit rowid aliases and
/// PostgreSQL's default 63-byte truncation when protecting the key.
fn check_batch_update_columns(
  id_column : String,
  sets : Array[(String, Value)],
  style : Placeholder,
) -> Unit raise DbError {
  check_column_name(id_column)
  guard sets.length() < batch_bind_limit(style) else {
    raise DbError::Invalid("update_many exceeds the parameter limit")
  }
  let key = id_column.to_lower()
  for (name, _) in sets {
    let target = name.to_lower()
    if style is Dollar && (key.length() > 63 || target.length() > 63) {
      raise DbError::Invalid("update_many columns must be at most 63 bytes")
    }
    if target == key ||
      (style is Question && target is ("rowid" | "_rowid_" | "oid")) {
      raise DbError::Invalid("update_many cannot assign the key: " + name)
    }
  }
}

///|
/// Apply distinct integer-key updates in order, returning the affected count.
/// A missing or nonunique key fails the whole batch, including when nested.
pub fn[T] Table::update_many(
  self : Table[T],
  conn : Conn,
  rows : Array[(Int64, Array[(String, Value)])],
) -> Int64 raise DbError {
  if !rows.is_empty() {
    self.check_assignments(rows[0].1)
  }
  let batch = render_batch_update(self.name, rows, self.id_column, SqliteTable)
  conn.transaction(fn(c) -> Int64 raise {
    let stmt = c.prepare(batch[0].text)
    defer stmt.finalize()
    for sql in batch {
      stmt.execute(sql.params)
      guard c.changes() == 1L else {
        raise DbError::Step("update_many expected one row per key")
      }
    }
    batch.length().to_int64()
  }) catch {
    DbError::_ as e => raise e
    _ => raise DbError::Step("update_many transaction failed")
  }
}
