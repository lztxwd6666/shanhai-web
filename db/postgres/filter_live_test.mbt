///|
async test "nested filters keep bound PostgreSQL assignments and predicates in order" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE people (id int, tenant int, name text)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO people VALUES (1, 7, 'Ada'), (2, 7, 'Ben'), (3, 8, 'Ada'), (4, 7, NULL)",
    ),
  )
  let filter = @db.Filter::any([
    @db.Filter::pred(@db.Eq("name", @db.Text("Ada"))),
    @db.Filter::negate(
      @db.Filter::pred(@db.In("id", [@db.Integer(1L), @db.Integer(4L)])),
    ),
  ])
  let update = @db.Update::new("people")
    .set("name", @db.Text("O'Brien"))
    .where_eq("tenant", @db.Integer(7L))
    .where_filter(filter)
    .to_sql(style=@db.Dollar)
  assert_eq(conn.execute_params(update.text, params_of(update.params)), 2)
  let count = @db.Select::new("people")
    .where_filter(filter)
    .to_count_sql(style=@db.Dollar)
  let rows = conn.query_rows(count.text, params_of(count.params))
  assert_eq(@db.row_int(rows[0], "n"), Some(2L))
}
