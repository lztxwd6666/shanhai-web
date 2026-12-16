///|
test "insert returning columns snapshot the caller list" {
  let fields = ["id"]
  let query = Insert::new("orders")
    .set(["total"], [Integer(7L)])
    .returning_columns(fields)
  fields[0] = "total"
  for (style, bind) in [(@db.Question, "?"), (@db.Dollar, "$1")] {
    let sql = query.to_sql(style~)
    assert_eq(
      sql.text,
      "INSERT INTO orders (total) VALUES (" + bind + ") RETURNING id",
    )
    assert_eq(sql.params, [Integer(7L)])
  }
}
