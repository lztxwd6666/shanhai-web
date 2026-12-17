///|
test "migration order sorts exact signed versions without changing the input" {
  let low = -9223372036854775807L - 1L
  let high = 9223372036854775807L
  let input = [high, 9007199254740993L, 9007199254740992L, 0L, low].map(v => {
    Migration::new(version=v, name=v.to_string(), sql="SELECT 1")
  })
  let ordered = order(input)
  assert_eq(ordered.map(step => step.version()), [
    low, 0L, 9007199254740992L, 9007199254740993L, high,
  ])
  assert_eq(input.map(step => step.version()), [
    high, 9007199254740993L, 9007199254740992L, 0L, low,
  ])
  ordered.clear()
  assert_eq(input.length(), 5)
}

///|
test "migration order still reports the lowest duplicate version" {
  let input = [7L, 7L, 9L, 2L, 2L].map(v => {
    Migration::new(version=v, name="Catalog", sql="SELECT 1")
  })
  let rejected = try order(input) catch {
    MigrationError::DuplicateVersion(version) => Some(version)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some(2L))
}
