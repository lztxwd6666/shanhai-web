///|
test "WebSocket client helpers remain extension-free complete-frame primitives" {
  // Fragmented, compressed, binary and control server frames are outside the
  // helper boundary; callers must not mistake decode_client_text for a session.
  for
    wire in [
      b"\x01\x02hi", // fragmented text (FIN=0)
       b"\xc1\x02hi", // compressed text (RSV1)
       b"\x82\x02hi", // binary
       b"\x89\x00", // Ping control frame
    ] {
    let rejected = try {
      ignore(decode_client_text(wire[:]))
      false
    } catch {
      ClientTextDecodeError::NotCompleteText => true
      _ => false
    }
    assert_true(rejected)
  }
  let bad_mask = try {
    ignore(encode_client_text("hi", mask=b"\x00\x01"))
    false
  } catch {
    ClientTextError::InvalidMaskLength(2) => true
    _ => false
  }
  assert_true(bad_mask)
}
