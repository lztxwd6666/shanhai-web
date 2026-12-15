///|
test "RFC 850 dates use the receive date and time for the rolling century" {
  // 2026-12-15 12:00:00 UTC, independent of the test runner's wall clock.
  let received_at = 1797336000L
  assert_eq(
    parse_http_date_at("Wednesday, 01-Jan-70 00:00:00 GMT", received_at~),
    Some(3155760000L), // 2070-01-01 is less than 50 years away.
  )
  assert_eq(
    parse_http_date_at("Tuesday, 15-Dec-76 12:00:00 GMT", received_at~),
    Some(3375259200L), // Exactly 50 years is not more than 50.
  )
  assert_eq(
    parse_http_date_at("Wednesday, 15-Dec-76 12:00:01 GMT", received_at~),
    Some(219499201L), // One second later exceeds the limit; use 1976.
  )
  assert_eq(
    parse_http_date_at(
      "Sunday, 02-Jan-01 00:00:00 GMT",
      received_at=4070995200L,
    ),
    Some(4134067200L), // A 2099 recipient resolves this to 2101.
  )
}

///|
test "conventional HTTP date formats still agree" {
  let received_at = 1797336000L
  for
    value in [
      "Sun, 06 Nov 1994 08:49:37 GMT", "Sunday, 06-Nov-94 08:49:37 GMT", "Sun Nov  6 08:49:37 1994",
    ] {
    assert_eq(parse_http_date_at(value, received_at~), Some(784111777L))
  }
  for
    value in [
      "Tue, 15 Dec 2026 12:00:00 GMT", "Tuesday, 15-Dec-26 12:00:00 GMT", "Tue Dec 15 12:00:00 2026",
    ] {
    assert_eq(parse_http_date_at(value, received_at~), Some(1797336000L))
  }
}
