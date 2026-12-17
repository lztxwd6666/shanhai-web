///|
test "reclaim frees fully refilled entries without evicting partially used quota" {
  guard TokenBucketStore::new(max_entries=2, capacity=2UL, interval=10UL)
    is Some(store) else {
    fail("valid rate-limit store")
  }
  assert_eq(store.take("north", now=100UL), Some(true))
  assert_eq(store.take("north", now=100UL), Some(true))
  assert_eq(store.take("south", now=111UL), Some(true))
  assert_eq(store.reclaim_full(now=99UL), 0)
  assert_eq(store.reclaim_full(now=119UL), 0)
  assert_eq(store.take("west", now=119UL), None)
  assert_eq(store.reclaim_full(now=120UL), 1)
  assert_eq(store.take("west", now=120UL), Some(true))
  assert_eq(store.take("south", now=120UL), Some(true))
  assert_eq(store.take("south", now=120UL), Some(false))
  assert_eq(store.take("north", now=120UL), None)
}
