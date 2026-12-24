///|
fn parse_units(text : String) -> Int32? {
  guard !text.is_empty() && text.length() <= 3 else { return None }
  for ch in text {
    guard ch is ('0'..<='9') else { return None }
  }
  let n = @string.parse_int(text) catch { _ => return None }
  if n >= 1 && n <= 100 {
    Some(n)
  } else {
    None
  }
}

///|
fn valid_id(id : String) -> Bool {
  !id.is_empty() &&
  id.length() <= 64 &&
  id
  .iter()
  .all(c => {
    c is ('0'..<='9') ||
    c is ('a'..<='z') ||
    c is ('A'..<='Z') ||
    c == '-' ||
    c == '_'
  })
}

///|
fn saved_units(conn : @db.Conn, id : String) -> Int32? raise {
  let stmt = conn.prepare("SELECT units FROM receipts WHERE reservation_id = ?")
  defer stmt.finalize()
  guard stmt.first([@db.Text(id)]) is Some(row) else { return None }
  guard row.get("units") is Some(Integer(n)) && n >= 1L && n <= 100L else {
    raise Failure("invalid stored reservation quantity")
  }
  Some(n.to_int())
}

///|
fn settle(database : String, units : Int32, id : String?) -> Int32 raise {
  let conn = @db.Conn::open(path=database, busy_ms=8000)
  defer conn.close()
  conn.transaction_decide(conn => {
    // BEGIN IMMEDIATE holds the writer slot from this lookup to commit.
    // A duplicate returns the stored result without running the debit.
    if id is Some(key) && saved_units(conn, key) is Some(prior) {
      return @db.Rollback(if prior == units { 0 } else { 11 })
    }
    let receipt = conn.prepare(
      "INSERT INTO receipts(reservation_id, units) VALUES (?, ?)",
    )
    defer receipt.finalize()
    let qty = @db.Integer(units.to_int64())
    let key : @db.Value = match id {
      None => Null
      Some(key) => Text(key)
    }
    receipt.execute([key, qty])
    let stock = conn.prepare(
      "UPDATE stock SET units = units - ? WHERE id = ? AND units >= ?",
    )
    defer stock.finalize()
    stock.execute([qty, @db.Integer(1L), qty])
    if conn.changes() == 1L {
      @db.Commit(0)
    } else {
      @db.Rollback(10)
    }
  })
}
