///|
test "token bucket predicts availability without consuming tokens" {
  guard TokenBucket::new(capacity=1UL, interval=10UL, now=100UL) is Some(start) else {
    fail("valid bucket")
  }
  assert_eq(start.next_admissible_tick(now=100UL), Some(100UL))
  let (empty, admitted) = start.take(now=100UL)
  assert_true(admitted)
  assert_eq(empty.next_admissible_tick(now=99UL), Some(110UL))
  assert_eq(empty.next_admissible_tick(now=105UL), Some(110UL))
  assert_eq(empty.next_admissible_tick(now=109UL), Some(110UL))
  assert_eq(empty.next_admissible_tick(now=110UL), Some(110UL))
  assert_eq(empty.next_admissible_tick(now=111UL), Some(111UL))
  let (_, before) = empty.take(now=109UL)
  let (_, at) = empty.take(now=110UL)
  assert_false(before)
  assert_true(at)
}

///|
test "token bucket reports when the next refill is beyond its clock range" {
  let max_tick = 18446744073709551615UL
  guard TokenBucket::new(capacity=1UL, interval=2UL, now=max_tick - 2UL)
    is Some(start) else {
    fail("valid bucket")
  }
  let (empty, _) = start.take(now=max_tick - 2UL)
  assert_eq(empty.next_admissible_tick(now=max_tick - 1UL), Some(max_tick))
  let (spent, admitted) = empty.take(now=max_tick)
  assert_true(admitted)
  assert_eq(spent.next_admissible_tick(now=max_tick), None)
}
