///|
test "MySQL timeout options use seconds and round up positive milliseconds" {
  assert_eq(timeout_seconds(1), 1)
  assert_eq(timeout_seconds(999), 1)
  assert_eq(timeout_seconds(1000), 1)
  assert_eq(timeout_seconds(1001), 2)
  assert_eq(timeout_seconds(5000), 5)
  assert_eq(timeout_seconds(2147483647), 2147484)
  for ms in [0, -1] {
    let rejected = try {
      ignore(timeout_seconds(ms))
      false
    } catch {
      MysqlError::Connect(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}
