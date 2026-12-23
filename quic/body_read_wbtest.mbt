///|
test "bounded body read copies a complete scratch buffer" {
  let storage : FixedArray[Byte] = [b'a', b'b', b'c']
  let scratch = storage.unsafe_reinterpret_as_bytes()
  let first = copy_body_prefix(scratch, 3)
  storage[0] = b'd'
  let next = copy_body_prefix(scratch, 2)
  assert_eq(first, b"abc")
  assert_eq(next, b"db")
}
