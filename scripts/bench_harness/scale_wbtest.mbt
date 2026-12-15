///|
/// Millisecond timing can round a whole sample to zero on a fast machine.
test "an unresolved timing never becomes the denominator of a speedup" {
  assert_eq(speedup(450, 0), "n/a")
  assert_eq(speedup(0, 450), "n/a")
  assert_eq(speedup(450, 150), "3x")
}
