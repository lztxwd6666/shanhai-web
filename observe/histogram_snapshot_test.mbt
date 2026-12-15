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
