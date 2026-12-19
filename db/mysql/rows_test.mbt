///|
test "decode_cell preserves null, empty and arbitrary binary bytes" {
  let text : ColumnType = Text
  let int : ColumnType = Int
  let real : ColumnType = Real
  let bytes : ColumnType = Bytes
  assert_eq(decode_cell(None, Some(bytes)), @db.Null)
  assert_eq(decode_cell(Some(b""), Some(bytes)), @db.Blob(b""))
  assert_eq(
    decode_cell(Some(b"\x00\xffA"), Some(bytes)),
    @db.Blob(b"\x00\xffA"),
  )
  assert_eq(decode_cell(Some(b""), Some(text)), @db.Text(""))
  assert_eq(decode_cell(Some(b"\x00\xffA"), None), @db.Blob(b"\x00\xffA"))
  assert_eq(decode_cell(Some(@utf8.encode("oak")), None), @db.Text("oak"))
  assert_eq(decode_cell(Some(b"-42"), Some(int)), @db.Integer(-42L))
  assert_eq(decode_cell(Some(b"1.25"), Some(real)), @db.Real(1.25))
}

///|
test "decode_cell rejects malformed declared text, int and real values" {
  let text : ColumnType = Text
  let int : ColumnType = Int
  let real : ColumnType = Real
  let cases : Array[(Bytes?, ColumnType?, Int32)] = [
    (Some(b"\xff"), Some(text), 0),
    (Some(b"12x"), Some(int), 1),
    (Some(b"not-a-double"), Some(real), 2),
  ]
  for (cell, kind, column) in cases {
    let rejected = try {
      ignore(decode_cell(cell, kind, column~))
      false
    } catch {
      MysqlError::Decode(column=c) => c == column
      _ => false
    }
    assert_true(rejected, msg="column " + column.to_string())
  }
}
