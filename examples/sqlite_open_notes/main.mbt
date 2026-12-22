///|
struct ProjectCount {
  id : Int64
  name : String
  count : Int64
}

///|
impl @db.RowDecoder for ProjectCount with fn decode(row) {
  guard @db.row_int(row, "id") is Some(id) &&
    @db.row_text(row, "name") is Some(name) &&
    @db.row_int(row, "open_notes") is Some(count) else {
    return None
  }
  Some({ id, name, count, })
}

///|
fn report(
  conn : @db.Conn,
  team : Int64,
) -> Array[ProjectCount] raise @db.DbError {
  let sql = @db.Select::from_as("main.projects", "p")
    .left_join_as_filter(
      "main.notes",
      "n",
      "p.id",
      "n.project_id",
      @db.Filter::pred(@db.Eq("n.state", @db.Text("open"))),
    )
    .where_eq("p.team", @db.Integer(team))
    .group_by(["p.id", "p.name"], aggregates=[("open_notes", @db.Count("n.id"))])
    .order_by("p.id", @db.Asc)
    .to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.all_typed(sql.params)
}

///|
fn main {
  let result = try {
    guard @env.args() is [_, path] else { fail("expected disposable database") }
    let conn = @db.Conn::open_read_only(path~)
    defer conn.close()
    report(conn, 7L)
  } catch {
    error => abort(error.to_string())
  }
  for row in result {
    println("\{row.id},\{row.name},\{row.count}")
  }
}
