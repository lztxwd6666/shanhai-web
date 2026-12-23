///|
fn review_queue(path : String) -> Int64 raise {
  let conn = @db.Conn::open(path~)
  defer conn.close()
  let queue = @db.Table::new(
    name="main.review_queue",
    id_column="id",
    columns=["id", "team", "state", "urgency", "reviewed_by"],
    decode=row => @db.row_int(row, "id"),
  )
  let eligible = @db.Filter::all([
    @db.Filter::pred(@db.Eq("team", @db.Integer(7L))),
    @db.Filter::pred(@db.IsNull("reviewed_by")),
    @db.Filter::any([
      @db.Filter::pred(@db.Eq("state", @db.Text("ready"))),
      @db.Filter::pred(@db.Ge("urgency", @db.Integer(3L))),
    ]),
  ])
  let mut seen = []
  let result = queue.update_filter_validated(
    conn,
    [("reviewed_by", @db.Text("Ari"))],
    eligible,
    validate=row => {
      seen = row.names()
      [@validation.required(["reviewed_by"], row.get("reviewed_by"))].filter_map(entry =>
          entry,
      )
    },
  )
  assert_eq(seen, ["reviewed_by"])
  guard result is Ok(count) else { fail("assignment not accepted") }
  count
}

///|
fn main {
  guard @env.args() is [_, path] else {
    abort("expected disposable queue path")
  }
  let count = review_queue(path) catch { error => abort(error.to_string()) }
  println(count)
}
