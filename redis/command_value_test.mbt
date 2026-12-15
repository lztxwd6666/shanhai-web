///|
test "raw commands retain their original arguments when an array is reused" {
  let args = [b"SET", b"first", b"one"]
  let first = Command::from_bytes(args)
  args[1] = b"second"
  args[2] = b"two"
  let second = Command::from_bytes(args)
  assert_eq(first.encode(), b"*3\r\n$3\r\nSET\r\n$5\r\nfirst\r\n$3\r\none\r\n")
  assert_eq(
    second.encode(),
    b"*3\r\n$3\r\nSET\r\n$6\r\nsecond\r\n$3\r\ntwo\r\n",
  )
}
