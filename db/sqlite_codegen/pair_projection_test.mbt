///|
test "STRICT pair codegen preserves declared key order and computed projections" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE readings (slot INTEGER, batch INTEGER, value REAL NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(batch, slot)) STRICT, WITHOUT ROWID;" +
    "CREATE TABLE measured (slot INTEGER, batch INTEGER, value REAL NOT NULL, payload BLOB NOT NULL, size INT AS (length(payload)) STORED NOT NULL, PRIMARY KEY(batch, slot)) STRICT, WITHOUT ROWID;",
  )
  let name = @codegen.RowTypeName::parse("Reading").unwrap()
  let ordinary = @sqlite_codegen.render_table_source(
    conn,
    name,
    table="readings",
  )
  assert_true(
    ordinary.contains(
      "name=\"main.readings\", first_key=\"batch\", second_key=\"slot\"",
    ),
  )
  assert_true(ordinary.contains("field_value : Double\n"))
  assert_true(ordinary.contains("field_payload : Bytes\n"))
  assert_false(ordinary.contains(".with_writable_columns("))
  let projected = @sqlite_codegen.render_table_source(
    conn,
    name,
    table="measured",
  )
  assert_true(
    projected.contains(
      "name=\"main.measured\", first_key=\"batch\", second_key=\"slot\"",
    ),
  )
  assert_true(projected.contains("field_size : Int64\n"))
  assert_true(
    projected.contains(
      "columns=[\"slot\", \"batch\", \"value\", \"payload\", \"size\"]",
    ),
  )
  assert_true(
    projected.contains(".with_writable_columns([\"value\", \"payload\"])"),
  )
}
