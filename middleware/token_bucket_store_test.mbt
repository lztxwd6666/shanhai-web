///|
test "bounded token bucket store retains existing keys and allows explicit removal" {
  guard TokenBucketStore::new(max_entries=2, capacity=1UL, interval=10UL)
    is Some(store) else {
    fail("valid store")
  }
  assert_eq(store.take("north", now=100UL), Some(true))
  assert_eq(store.take("south", now=101UL), Some(true))
  assert_eq(store.take("west", now=102UL), None)
  assert_eq(store.take("north", now=102UL), Some(false))
  assert_eq(store.take("north", now=110UL), Some(true))
  assert_eq(store.take("south", now=110UL), Some(false))
  store.remove("west")
  assert_eq(store.take("west", now=110UL), None)
  store.remove("south")
  assert_eq(store.take("west", now=110UL), Some(true))
  assert_eq(store.take("south", now=111UL), None)
}

///|
test "bounded token bucket store rejects invalid settings" {
  assert_true(
    TokenBucketStore::new(max_entries=0, capacity=1UL, interval=1UL) is None,
  )
  assert_true(
    TokenBucketStore::new(max_entries=1, capacity=0UL, interval=1UL) is None,
  )
  assert_true(
    TokenBucketStore::new(max_entries=1, capacity=1UL, interval=0UL) is None,
  )
}
