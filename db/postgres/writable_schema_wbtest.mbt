///|
test "typed table keeps the declared write subset separate from its projection" {
  let schema = @db.TableSchema::new(
    name="notes",
    id_column="id",
    columns=["id", "body", "score"],
    decode=row => @db.row_int(row, "id"),
  ).with_writable_columns(["body"])
  let table = PgTable::from_schema(schema)
  assert_eq(table.columns, ["id", "body", "score"])
  table.check_assignments([("body", @db.Text("hello"))])
  let result = try {
    table.check_assignments([("score", @db.Integer(5L))])
    false
  } catch {
    _ => true
  }
  assert_true(result)
}
