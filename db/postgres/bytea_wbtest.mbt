///|
test "bytea escape output becomes exact bytes only for the bytea OID" {
  let escaped = "\\000\\\\A\\377"
  assert_eq(decode_bytea(escaped), Some(b"\x00\x5cA\xff"))
  assert_eq(decode_bytea("\\134 \\047~"), Some(b"\\ '~"))
  assert_eq(value_of(17, Some("")), @db.Blob(b""))
  assert_eq(value_of(17, Some("printable only")), @db.Blob(b"printable only"))
  assert_eq(value_of(17, None), @db.Null)
  assert_eq(value_of(25, Some(escaped)), @db.Text(escaped))
  assert_eq(value_of(25, Some("")), @db.Text(""))
  assert_eq(decode_bytea("\\x005c41FF"), Some(b"\x00\x5cA\xff"))
}

///|
test "invalid or incomplete bytea output remains text rather than yielding partial bytes" {
  for
    text in [
      "\\", "\\0", "\\01", "\\128", "\\400", "\\777", "\\z", "\\x0", "\\xgg", "\\x00 5c",
      "x\\45", "x\\", "ñ", "\u0000", "\n", "abc\u007f",
    ] {
    assert_eq(decode_bytea(text), None, msg=text)
    assert_eq(value_of(17, Some(text)), @db.Text(text))
  }
}
