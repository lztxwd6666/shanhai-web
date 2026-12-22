///|
test "left join ON binds before WHERE in both placeholder styles" {
  let select = @db.Select::from_as("projects", "p")
    .columns(["p.id", "n.body"])
    .left_join_as_filter(
      "notes",
      "n",
      "p.id",
      "n.project_id",
      @db.Filter::any([
        @db.Filter::pred(@db.Eq("n.state", @db.Text("open"))),
        @db.Filter::pred(@db.Eq("n.state", @db.Text("waiting"))),
      ]),
    )
    .where_eq("p.team", @db.Integer(7L))
  let q = select.to_sql()
  let pg = select.to_sql(style=@db.Dollar)
  assert_eq(q.params, [@db.Text("open"), @db.Text("waiting"), @db.Integer(7L)])
  assert_eq(pg.params, q.params)
  assert_eq(select.to_count_sql().params, q.params)
  assert_eq(select.to_count_sql(style=@db.Dollar).params, q.params)
  assert_true(
    q.text.contains(
      "ON p.id = n.project_id AND ((n.state = ? OR n.state = ?)) WHERE p.team = ?",
    ),
  )
  assert_true(
    pg.text.contains(
      "ON p.id = n.project_id AND ((n.state = $1 OR n.state = $2)) WHERE p.team = $3",
    ),
  )
}
