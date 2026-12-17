///|
test "client connection preface sends SETTINGS with push disabled" {
  assert_eq(
    client_start_bytes(),
    b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n\x00\x00\x06\x04\x00\x00\x00\x00\x00\x00\x02\x00\x00\x00\x00",
  )
}
