///|
test "token bucket admits a burst then refills at caller ticks" {
  guard TokenBucket::new(capacity=2UL, interval=10UL, now=100UL) is Some(start) else {
    fail("valid bucket")
  }
  let mut bucket = start
  let steps = [
    (100UL, true),
    (100UL, true),
    (109UL, false),
    (115UL, true),
    (114UL, false),
    (119UL, false),
    (120UL, true),
    (190UL, true),
    (190UL, true),
    (190UL, false),
  ]
  for (tick, expected) in steps {
    let (next, actual) = bucket.take(now=tick)
    assert_eq(actual, expected)
    bucket = next
  }
}

///|
test "token bucket rejects zero settings" {
  assert_true(TokenBucket::new(capacity=0UL, interval=1UL, now=0UL) is None)
  assert_true(TokenBucket::new(capacity=1UL, interval=0UL, now=0UL) is None)
}
