///|
test "union_all preserves branch selection and bind order" {
  let active = @db.Select::new("active")
    .columns_as([("id", "receipt_id")])
    .where_eq("team", @db.Integer(7L))
    .order_by("id", @db.Desc)
    .limit(2)
  let archive = @db.Select::new("archive")
    .columns_as([("receipt", "receipt_id")])
    .where_eq("team", @db.Integer(8L))
  let order = [("receipt_id", @db.Asc)]
  let q = active.union_all_sql(archive, order~)
  let pg = active.union_all_sql(archive, order~, style=@db.Dollar)
  assert_eq(q.params, [@db.Integer(7L), @db.Integer(8L)])
  assert_eq(pg.params, q.params)
  assert_eq(
    q.text,
    "SELECT * FROM (SELECT id AS \"receipt_id\" FROM active WHERE team = ? ORDER BY id DESC LIMIT 2) AS union_left UNION ALL SELECT * FROM (SELECT receipt AS \"receipt_id\" FROM archive WHERE team = ?) AS union_right ORDER BY 1 ASC",
  )
  assert_eq(
    pg.text,
    "SELECT * FROM (SELECT id AS \"receipt_id\" FROM active WHERE team = $1 ORDER BY id DESC LIMIT 2) AS union_left UNION ALL SELECT * FROM (SELECT receipt AS \"receipt_id\" FROM archive WHERE team = $2) AS union_right ORDER BY 1 ASC",
  )
}
