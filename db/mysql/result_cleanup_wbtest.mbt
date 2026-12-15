///|
test "later MySQL result failures retire unusable clients, not server errors" {
  // Incomplete read, unknown client error, disconnected, out-of-sync,
  // packet/TLS/framing errors and MariaDB's result metadata limit.
  for code in [-1, 2000, 2006, 2008, 2013, 2014, 2020, 2026, 2027, 2055, 5027] {
    assert_true(must_close_after_drain(code))
  }
  // Success, duplicate key, missing table, foreign key, and CHECK errors.
  for code in [0, 1062, 1146, 1452, 3819, 4025] {
    assert_false(must_close_after_drain(code))
  }
}
