///|
test "binary object identifiers preserve unsigned values and text parity" {
  for
    (bytes, decimal) in [
      (b"\x00\x00\x00\x00", "0"),
      (b"\x00\x00\x30\x39", "12345"),
      (b"\x80\x00\x00\x00", "2147483648"),
      (b"\xff\xff\xff\xff", "4294967295"),
    ] {
    assert_true(binary_oid_supported(26))
    assert_eq(binary_value(26, bytes[:]), @db.Text(decimal))
    assert_eq(binary_value(26, bytes[:]), value_of(26, Some(decimal)))
  }
}
