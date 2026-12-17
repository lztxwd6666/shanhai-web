///|
test "binary UUID display is lowercase and preserves every byte" {
  let bytes = b"\x01\x23\x45\x67\x89\xab\xcd\xef\x80\xff\x00\x01\x02\x03\x04\x05"
  assert_eq(
    binary_value(2950, bytes[:]),
    @db.Text("01234567-89ab-cdef-80ff-000102030405"),
  )
}
