///|
test "plain columns snapshot a distinct page and its count" {
  let fields = ["team"]
  let query = Select::new("sales")
    .columns(fields)
    .where_eq("account", Integer(7L))
    .distinct()
    .limit(1)
  fields[0] = "region"
  for (style, bind) in [(@db.Question, "?"), (@db.Dollar, "$1")] {
    let select = "SELECT DISTINCT team FROM sales WHERE account = " + bind
    let page = query.to_sql(style~)
    let total = query.to_count_sql(style~)
    assert_eq(page.text, select + " LIMIT 1")
    assert_eq(
      total.text,
      "SELECT COUNT(*) AS n FROM (" + select + ") AS distinct_rows",
    )
    assert_eq(page.params, [Integer(7L)])
    assert_eq(total.params, page.params)
  }
}
