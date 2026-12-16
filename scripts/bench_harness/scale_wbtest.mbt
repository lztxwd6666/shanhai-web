///|
/// Millisecond timing can round a whole sample to zero on a fast machine.
test "an unresolved timing never becomes the denominator of a speedup" {
  assert_eq(speedup(450, 0), "n/a")
  assert_eq(speedup(0, 450), "n/a")
  assert_eq(speedup(450, 150), "3x")
}

///|
test "fixed elapsed samples convert microseconds to integer display units" {
  assert_eq(sample_metrics(625.5, 1000), Some((625L, 1598721L)))
  assert_eq(sample_metrics(5000.0, 2000), Some((2500L, 400000L)))
  assert_eq(sample_metrics(1.0, 2000), None)
  assert_eq(sample_metrics(5000.0, 0), None)
  for elapsed in [0.0, -1.0, 0.0 / 0.0, 1.0 / 0.0, 1.0e30] {
    assert_eq(sample_metrics(elapsed, 2000), None)
  }
}

///|
test "adaptive timing uses a five millisecond threshold and fixed work cap" {
  assert_eq(next_sample_iterations(4999.0, 2000), Some(4000))
  assert_eq(next_sample_iterations(5000.0, 2000), None)
  assert_eq(next_sample_iterations(0.0 / 0.0, 2000), Some(4000))
  let mut count = 0
  let mut iterations = 2000
  while next_sample_iterations(0.0, iterations) is Some(next) {
    iterations = next
    count += 1
  }
  assert_eq(count, 8)
  assert_eq(iterations, 512000)
}
