///|
/// Immutable state for a single token bucket. The caller owns the clock and
/// any synchronization or key-to-bucket storage.
pub struct TokenBucket {
  capacity : UInt64
  tokens : UInt64
  interval : UInt64
  last_tick : UInt64
}

///|
/// Start full, refilling one token per interval in caller-defined tick units.
/// A zero capacity or refill interval is invalid.
pub fn TokenBucket::new(
  capacity~ : UInt64,
  interval~ : UInt64,
  now~ : UInt64,
) -> TokenBucket? {
  if capacity == 0UL || interval == 0UL {
    None
  } else {
    Some({ capacity, tokens: capacity, interval, last_tick: now, })
  }
}

///|
/// Attempt to spend one token, returning the new state and admission decision.
/// Refill follows whole intervals from the starting tick, retaining the
/// fractional interval and discarding excess tokens at capacity. A backward
/// tick does not refill or rewind the clock anchor.
pub fn TokenBucket::take(
  self : TokenBucket,
  now~ : UInt64,
) -> (TokenBucket, Bool) {
  self.take_cost(now~, cost=1UL)
}

///|
fn TokenBucket::take_cost(
  self : TokenBucket,
  now~ : UInt64,
  cost~ : UInt64,
) -> (TokenBucket, Bool) {
  guard cost > 0UL && cost <= self.capacity else { return (self, false) }
  let elapsed = if now > self.last_tick { now - self.last_tick } else { 0UL }
  let refill = elapsed / self.interval
  let advance = elapsed - elapsed % self.interval
  let room = self.capacity - self.tokens
  let tokens = self.tokens + (if refill < room { refill } else { room })
  let admitted = tokens >= cost
  let tokens = if admitted { tokens - cost } else { tokens }
  (
    {
      capacity: self.capacity,
      tokens,
      interval: self.interval,
      last_tick: self.last_tick + advance,
    },
    admitted,
  )
}

///|
/// Earliest tick at or after `now` at which one token is available, assuming
/// no other take occurs. Does not consume a token. Returns None if the next
/// refill lies beyond the UInt64 clock range. Units are the caller's ticks,
/// not necessarily seconds.
pub fn TokenBucket::next_admissible_tick(
  self : TokenBucket,
  now~ : UInt64,
) -> UInt64? {
  let (state, admitted) = self.take(now~)
  if admitted {
    return Some(now)
  }
  if state.interval > 18446744073709551615UL - state.last_tick {
    return None
  }
  Some(state.last_tick + state.interval)
}
