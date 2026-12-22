///|
struct JobCounts {
  total : Int64
  open_n : Int64
  overdue_n : Int64
}

///|
impl @db.RowDecoder for JobCounts with fn decode(row) {
  guard @db.row_int(row, "total") is Some(total) &&
    @db.row_int(row, "open_n") is Some(open_n) &&
    @db.row_int(row, "overdue_n") is Some(overdue_n) else {
    return None
  }
  Some({ total, open_n, overdue_n, })
}

///|
fn report(conn : @db.Conn, team : Int64) -> JobCounts raise @db.DbError {
  let open_filter = @db.Filter::pred(@db.Eq("state", @db.Text("open")))
  let sql = @db.Select::new("jobs")
    .where_eq("team", @db.Integer(team))
    .aggregate([("total", @db.CountAll)])
    .count_matching(open_filter, label="open_n")
    .count_matching(
      @db.Filter::all([
        open_filter,
        @db.Filter::pred(@db.Lt("due", @db.Integer(10L))),
      ]),
      label="overdue_n",
    )
    .to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  guard stmt.all_typed(sql.params) is [counts] else {
    raise @db.DbError::Invalid("expected one scalar report row")
  }
  counts
}

///|
fn main {
  guard @env.args() is [_, path] else {
    fail("expected disposable jobs database")
  }
  let conn = @db.Conn::open_read_only(path~) catch {
    error => abort(error.to_string())
  }
  defer conn.close()
  for team in [7L, 9L] {
    let counts = report(conn, team) catch { error => abort(error.to_string()) }
    println("\{team},\{counts.total},\{counts.open_n},\{counts.overdue_n}")
  }
}
