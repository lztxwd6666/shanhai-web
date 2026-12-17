///|
test "one table schema creates independently owned SQLite and PostgreSQL projections" {
  let projection = ["id"]
  let schema = @db.TableSchema::new(
    name="items",
    id_column="id",
    columns=projection,
    decode=row => @db.row_int(row, "id"),
  )
  projection[0] = "changed"
  let sqlite = @db.Table::from_schema(schema)
  let postgres = PgTable::from_schema(schema)
  sqlite.columns[0] = "renamed"
  assert_eq(postgres.columns, ["id"])
  assert_eq(@db.Table::from_schema(schema).columns, ["id"])
}
