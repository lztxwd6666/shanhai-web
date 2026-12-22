///|
test "conditional counts render projection bind values before the team filter" {
  let query = @db.Select::new("jobs")
    .aggregate([("total", @db.CountAll)])
    .count_matching(
      @db.Filter::pred(@db.Eq("state", @db.Text("open"))),
      label="open_n",
    )
    .count_matching(
      @db.Filter::all([
        @db.Filter::pred(@db.Eq("state", @db.Text("open"))),
        @db.Filter::pred(@db.Lt("due", @db.Integer(10L))),
      ]),
      label="overdue_n",
    )
    .where_eq("team", @db.Integer(7L))
  let q = query.to_sql()
  let pg = query.to_sql(style=@db.Dollar)
  assert_eq(q.params, [
    @db.Text("open"),
    @db.Text("open"),
    @db.Integer(10L),
    @db.Integer(7L),
  ])
  assert_eq(pg.params, q.params)
  assert_true(
    q.text.contains("COUNT(CASE WHEN state = ? THEN 1 END) AS open_n"),
  )
  assert_true(
    pg.text.contains(
      "COUNT(CASE WHEN (state = $2 AND due < $3) THEN 1 END) AS overdue_n FROM jobs WHERE team = $4",
    ),
  )
}

///|
test "grouped conditional count binds projection, source and HAVING values in order" {
  let filter = @db.Filter::pred(@db.Eq("state", @db.Text("open")))
  let report = @db.Select::new("jobs")
    .group_by(["owner"], aggregates=[("total", @db.CountAll)])
    .count_matching(filter, label="open_n")
    .where_eq("team", @db.Integer(7L))
    .having("open_n", @db.AtLeast, @db.Integer(1L))
  let expected = [
    @db.Text("open"),
    @db.Integer(7L),
    @db.Text("open"),
    @db.Integer(1L),
  ]
  assert_eq(report.to_sql().params, expected)
  assert_eq(report.to_count_sql().params, expected)
  let pg = report.to_sql(style=@db.Dollar)
  assert_eq(pg.params, expected)
  assert_eq(report.to_count_sql(style=@db.Dollar).params, expected)
  assert_true(
    pg.text.contains("HAVING COUNT(CASE WHEN state = $3 THEN 1 END) >= $4"),
  )
}
