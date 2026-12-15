///|
test "a row drops unpaired values and keeps independent paired copies" {
  let names = ["first"]
  let values = [@db.Integer(1L), @db.Integer(2L)]
  let row = @db.Row::new(names, values)
  names[0] = "changed"
  values[0] = @db.Integer(3L)
  assert_eq(row.names(), ["first"])
  assert_eq(row.values(), [@db.Integer(1L)])
  assert_eq(row.at(1), None)
  let more_names = @db.Row::new(["first", "unpaired"], [@db.Integer(4L)])
  assert_eq(more_names.names(), ["first"])
  assert_eq(more_names.values(), [@db.Integer(4L)])
}
