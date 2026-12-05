///|
test "64-bit length with the MSB set is rejected" {
  // fin+text, 127 (64-bit length), then a length with bit 63 set.
  let buf = b"\x81\x7f\x80\x00\x00\x00\x00\x00\x00\x01"
  let r = try {
    ignore(decode(buf, is_client=false))
    false
  } catch {
    FrameError::TooLarge(..) => true
    _ => false
  }
  assert_true(r)
}
