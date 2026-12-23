///|
test "weighted bucket refill and spending is atomic" {
  guard TokenBucket::new(capacity=3UL, interval=10UL, now=100UL) is Some(full) else {
    fail("expected a valid bucket")
  }
  let (remaining, admitted) = full.take_cost(now=100UL, cost=2UL)
  assert_true(admitted)
  assert_eq(remaining.tokens, 1UL)
  let (uncharged, enough) = remaining.take_cost(now=105UL, cost=2UL)
  assert_false(enough)
  assert_eq(uncharged.tokens, 1UL)
  assert_eq(uncharged.last_tick, 100UL)
  let (empty, after_refill) = uncharged.take_cost(now=113UL, cost=2UL)
  assert_true(after_refill)
  assert_eq(empty.tokens, 0UL)
  assert_eq(empty.last_tick, 110UL)
}

///|
test "invalid weighted charges allocate no entry and spend no tokens" {
  guard TokenBucketStore::new(max_entries=1, capacity=3UL, interval=10UL)
    is Some(store) else {
    fail("expected a valid bucket store")
  }
  assert_eq(store.take_cost("unused", now=100UL, cost=0UL), None)
  assert_eq(store.take_cost("unused", now=100UL, cost=4UL), None)
  assert_eq(store.take_cost("retained", now=100UL, cost=2UL), Some(true))
  assert_eq(store.take_cost("retained", now=110UL, cost=4UL), None)
  guard store.buckets.get("retained") is Some(unchanged) else {
    fail("expected the original bucket")
  }
  assert_eq((unchanged.tokens, unchanged.last_tick), (1UL, 100UL))
  assert_eq(store.take_cost("retained", now=100UL, cost=1UL), Some(true))
  assert_eq(store.reclaim_full(now=120UL), 0)
  assert_eq(store.reclaim_full(now=130UL), 1)
}
