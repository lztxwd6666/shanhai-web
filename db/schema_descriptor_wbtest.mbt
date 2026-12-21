///|
test "writable subset is a validated and independent schema snapshot" {
  let projection = ["id", "body", "score"]
  let schema = TableSchema::new(
    name="notes",
    id_column="id",
    columns=projection,
    decode=row => row_int(row, "id"),
  )
  let input = ["body"]
  let restricted = schema.with_writable_columns(input)
  input[0] = "score"
  let copy = restricted.writable_columns()
  copy[0] = "score"
  assert_eq(restricted.columns(), projection)
  assert_eq(restricted.writable_columns(), ["body"])
  assert_eq(schema.writable_columns(), projection)
  assert_eq(restricted.with_writable_columns([]).writable_columns(), [])
  for columns in [["body", "body"], ["not_projected"], ["notes.body"]] {
    let refused = try {
      ignore(schema.with_writable_columns(columns))
      false
    } catch {
      DbError::Invalid(_) => true
      _ => false
    }
    assert_true(refused)
  }
}
