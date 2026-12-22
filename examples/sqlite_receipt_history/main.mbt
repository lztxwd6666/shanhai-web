///|
struct Receipt {
  id : Int64
  label : String
}

///|
impl @db.RowDecoder for Receipt with fn decode(row) {
  guard @db.row_int(row, "receipt_id") is Some(id) &&
    @db.row_text(row, "label") is Some(label) else {
    return None
  }
  Some({ id, label, })
}

///|
fn history(conn : @db.Conn, team : Int64) -> Array[Receipt] raise @db.DbError {
  let active = @db.Select::new("main.active_receipts")
    .columns_as([("id", "receipt_id"), ("label", "label")])
    .where_eq("team", @db.Integer(team))
    .order_by("id", @db.Desc)
    .limit(2)
  let archive = @db.Select::new("main.archive_receipts")
    .columns_as([("receipt", "receipt_id"), ("description", "label")])
    .where_eq("team", @db.Integer(team))
  let sql = active.union_all_sql(archive, order=[
    ("receipt_id", @db.Asc),
    ("label", @db.Asc),
  ])
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.all_typed(sql.params)
}

///|
fn main {
  let rows = try {
    guard @env.args() is [_, path] else {
      fail("expected disposable receipt database")
    }
    let conn = @db.Conn::open_read_only(path~)
    defer conn.close()
    history(conn, 7L)
  } catch {
    error => abort(error.to_string())
  }
  for row in rows {
    println("\{row.id},\{row.label}")
  }
}
