///|
test "histogram snapshot reports detached bounds counts and totals by series" {
  let registry = Registry::new()
  let route = "queue=\"ready\""
  registry.observe("wait_ms", 6L, labels=route, bounds=[50L, 10L, 10L])
  registry.observe("wait_ms", 80L, labels=route)
  registry.observe("wait_ms", 3L, labels="queue=\"done\"", bounds=[5L])
  assert_true(registry.histogram_snapshot("wait_ms") is None)
  assert_true(registry.histogram_snapshot("unknown", labels=route) is None)
  let snapshot = registry.histogram_snapshot("wait_ms", labels=route).unwrap()
  assert_eq(snapshot.name, "wait_ms")
  assert_eq(snapshot.labels, route)
  assert_eq(snapshot.bounds, [10L, 50L])
  assert_eq(snapshot.counts, [1UL, 0UL, 1UL])
  assert_eq(snapshot.total, 2UL)
  assert_eq(snapshot.sum, 86L)

  registry.observe("wait_ms", 20L, labels=route)
  assert_eq(snapshot.counts, [1UL, 0UL, 1UL])
  assert_eq(snapshot.total, 2UL)
  assert_eq(snapshot.sum, 86L)
  snapshot.bounds[0] = 5L
  snapshot.counts[0] = 99UL

  let current = registry.histogram_snapshot("wait_ms", labels=route).unwrap()
  assert_eq(current.bounds, [10L, 50L])
  assert_eq(current.counts, [1UL, 1UL, 1UL])
  assert_eq(current.total, 3UL)
  assert_eq(current.sum, 106L)
  assert_eq(registry.histogram("wait_ms", labels=route), Some([1UL, 1UL, 1UL]))
  let other = registry
    .histogram_snapshot("wait_ms", labels="queue=\"done\"")
    .unwrap()
  assert_eq(other.bounds, [5L])
  assert_eq(other.counts, [1UL, 0UL])
}

///|
test "wide histograms include exact bounds and place gaps in the next bucket" {
  let registry = Registry::new()
  let bounds = Array::makei(257, i => (i - 128).to_int64() * 2L)
  // Each finite upper bound receives itself and, for alternate buckets,
  // a value in the gap just below it. The last observation goes to +Inf.
  let expected = []
  for i, bound in bounds {
    registry.observe("offset", bound, bounds~)
    if i % 2 == 0 {
      registry.observe("offset", bound - 1L)
      expected.push(2UL)
    } else {
      expected.push(1UL)
    }
  }
  registry.observe("offset", 257L)
  expected.push(1UL)
  let snapshot = registry.histogram_snapshot("offset").unwrap()
  assert_eq(snapshot.counts, expected)
  assert_eq(snapshot.total, 387UL)
  assert_eq(snapshot.sum, 128L)
}

///|
test "histogram records the first match after its live bounds are reordered" {
  let registry = Registry::new()
  registry.observe("work_ms", 5L, bounds=[10L, 20L, 30L, 40L, 50L])
  let histograms = registry.histograms
  let bounds = histograms[0].bounds
  bounds[1] = 50L
  bounds[4] = 20L
  registry.observe("work_ms", 45L)
  assert_eq(registry.histogram("work_ms"), Some([1UL, 1UL, 0UL, 0UL, 0UL, 0UL]))
}

///|
test "histogram records overflow in the last count after its live bounds shrink" {
  let registry = Registry::new()
  registry.observe("work_ms", 10L, bounds=[5L, 15L, 20L])
  let histograms = registry.histograms
  let bounds = histograms[0].bounds
  ignore(bounds.pop())
  registry.observe("work_ms", 40L)
  assert_eq(registry.histogram("work_ms"), Some([0UL, 1UL, 0UL, 1UL]))
  bounds.clear()
  registry.observe("work_ms", 50L)
  assert_eq(registry.histogram("work_ms"), Some([0UL, 1UL, 0UL, 2UL]))
}
