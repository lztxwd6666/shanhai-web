///|
/// Protocol-limit regression tests.

///|
test "a declared message length above the cap is refused" {
  // Type byte, then a length field of 0x7FFFFFFF.
  let frame = b"T\x7f\xff\xff\xff"
  let refused = try {
    let _ = parse_message(frame)
    false
  } catch {
    PgError::Protocol(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "a DataRow length other than -1 cannot be negative" {
  // count=1, then a length of 0xFFFFFFFE (-2).
  let payload = b"\x00\x01\xff\xff\xff\xfe"
  let refused = try {
    let _ = parse_data_row(payload)
    false
  } catch {
    PgError::Protocol(_) => true
    _ => false
  }
  assert_true(refused)
}
