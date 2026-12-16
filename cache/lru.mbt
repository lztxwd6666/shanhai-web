///|
/// A single-process LRU cache.
///
/// Bounded by entry count: an unbounded cache is a memory leak with a friendly
/// name. Eviction is least-recently-used, tracked by a monotonically increasing
/// clock on every access — a policy that costs one integer write per hit and
/// needs no linked-list surgery.
pub struct Lru {
  capacity : Int32
  entries : Map[String, Entry]
  mut clock : Int64
  priv now_ms : () -> Int64
}

///|
struct Entry {
  mut value : Bytes
  /// Elapsed-time deadline in milliseconds, or 0 for none.
  mut expires_at_ms : Int64
  mut last_used : Int64
}

///|
/// A nonpositive capacity disables caching.
pub fn Lru::new(capacity~ : Int32 = 1024) -> Lru {
  let origin = @bench.monotonic_clock_start()
  Lru::with_clock(capacity, () => {
    let elapsed_ms = @bench.monotonic_clock_end(origin) / 1000.0
    if !elapsed_ms.is_finite() || elapsed_ms < 0.0 {
      -1L
    } else if elapsed_ms >= MAX_DEADLINE_MS.to_double() {
      MAX_DEADLINE_MS
    } else {
      elapsed_ms.to_int64()
    }
  })
}

///|
/// A negative reading means no reliable elapsed time is available.
fn Lru::with_clock(capacity : Int32, now_ms : () -> Int64) -> Lru {
  { capacity, entries: Map([]), clock: 0L, now_ms, }
}

///|
fn Lru::tick(self : Lru) -> Int64 {
  self.clock = self.clock + 1L
  self.clock
}

///|
fn Entry::expired(self : Entry, now_ms : Int64) -> Bool {
  self.expires_at_ms != 0L && (now_ms < 0L || self.expires_at_ms <= now_ms)
}

///|
pub impl Cache for Lru with fn get(self, key) {
  match self.entries.get(key) {
    None => None
    Some(entry) =>
      if entry.expired((self.now_ms)()) {
        self.entries.remove(key)
        None
      } else {
        entry.last_used = self.tick()
        Some(entry.value)
      }
  }
}

///|
const MAX_DEADLINE_MS : Int64 = 9223372036854775807L

///|
pub impl Cache for Lru with fn set(self, key, value, ttl_s~) {
  if self.capacity <= 0 {
    return
  }
  let elapsed_now = (self.now_ms)()
  if ttl_s > 0L && elapsed_now < 0L {
    // A replacement with unknown lifetime must not leave an older hit behind.
    self.entries.remove(key)
    return
  }
  // Use the full clock reading so crossing a whole-second boundary cannot
  // expire a new entry early. Saturate both conversion and addition.
  let expires_at_ms = if ttl_s <= 0L {
    0L
  } else if ttl_s > MAX_DEADLINE_MS / 1000L {
    MAX_DEADLINE_MS
  } else {
    let ttl_ms = ttl_s * 1000L
    if elapsed_now > MAX_DEADLINE_MS - ttl_ms {
      MAX_DEADLINE_MS
    } else {
      elapsed_now + ttl_ms
    }
  }
  let now = self.tick()
  match self.entries.get(key) {
    Some(entry) => {
      entry.value = value
      entry.expires_at_ms = expires_at_ms
      entry.last_used = now
    }
    None => {
      if self.entries.length() >= self.capacity {
        self.evict_one(elapsed_now)
      }
      self.entries[key] = { value, expires_at_ms, last_used: now, }
    }
  }
}

///|
pub impl Cache for Lru with fn delete(self, key) {
  self.entries.remove(key)
}

///|
/// Reclaim an expired slot before evicting the least recently used live entry.
fn Lru::evict_one(self : Lru, elapsed_now : Int64) -> Unit {
  let mut victim : String? = None
  let mut oldest = 9223372036854775807L
  for pair in self.entries {
    let (k, entry) = pair
    if entry.expired(elapsed_now) {
      victim = Some(k)
      break
    }
    if entry.last_used < oldest {
      oldest = entry.last_used
      victim = Some(k)
    }
  }
  match victim {
    Some(k) => self.entries.remove(k)
    None => ()
  }
}

///|
/// The number of live entries, excluding expired slots awaiting reuse.
pub fn Lru::size(self : Lru) -> Int32 {
  let now = (self.now_ms)()
  let mut count = 0
  for _, entry in self.entries {
    if !entry.expired(now) {
      count += 1
    }
  }
  count
}

///|
async test "lru stores and evicts" {
  let c = Lru::new(capacity=2)
  Cache::set(c, "a", b"1", ttl_s=0L)
  Cache::set(c, "b", b"2", ttl_s=0L)
  assert_eq(Cache::get(c, "a"), Some(b"1"))
  // "b" is now the least recently used; adding "c" evicts it.
  Cache::set(c, "c", b"3", ttl_s=0L)
  assert_eq(Cache::get(c, "a"), Some(b"1"))
  assert_eq(Cache::get(c, "b"), None)
  assert_eq(Cache::get(c, "c"), Some(b"3"))
}

///|
async test "get_or_load caches the result" {
  let c = Lru::new()
  let calls = @ref.Ref(0)
  let load = async fn() {
    @async.pause()
    calls.val = calls.val + 1
    b"computed"
  }
  let first = get_or_load(c, "k", ttl_s=0L, load) catch { _ => fail("load") }
  let second = get_or_load(c, "k", ttl_s=0L, load) catch { _ => fail("load2") }
  assert_eq(first, b"computed")
  assert_eq(second, b"computed")
  assert_eq(calls.val, 1)
}

///|
/// `ttl_s` is seconds, not cache operations.
///
/// The old expiry used the logical LRU clock, so a 3600-second entry expired
/// after 3600 `get` calls. 10,000 accesses must not consume a one-hour TTL.
async test "ttl is elapsed seconds, not operations" {
  let c = Lru::new(capacity=4)
  Cache::set(c, "k", b"v", ttl_s=3600L) catch {
    _ => fail("set")
  }
  for _ in 0..<10000 {
    ignore(Cache::get(c, "k") catch { _ => None })
  }
  let alive = Cache::get(c, "k") catch { _ => None }
  match alive {
    Some(v) => assert_eq(v, b"v")
    None => fail("entry expired after operations, not seconds")
  }
}

///|
async test "nonpositive capacity does not retain entries" {
  for capacity in [0, -1] {
    let cache = Lru::new(capacity~)
    Cache::set(cache, "item", b"data", ttl_s=0L)
    assert_eq(cache.size(), 0)
    assert_eq(Cache::get(cache, "item"), None)
  }
}

///|
async test "large TTL does not wrap around" {
  let cache = Lru::new()
  Cache::set(cache, "item", b"data", ttl_s=9223372036854775807L)
  assert_eq(Cache::get(cache, "item"), Some(b"data"))
}

///|
async test "expired slots do not count or displace live entries" {
  let now = @ref.Ref(500L)
  let cache = Lru::with_clock(2, () => now.val)
  Cache::set(cache, "expired", b"new", ttl_s=1L)
  Cache::set(cache, "live", b"old", ttl_s=0L)
  assert_eq(Cache::get(cache, "expired"), Some(b"new"))
  now.val = 1500L
  assert_eq(cache.size(), 1)
  Cache::set(cache, "other", b"new", ttl_s=0L)
  assert_eq(Cache::get(cache, "live"), Some(b"old"))
  assert_eq(Cache::get(cache, "expired"), None)
  assert_eq(Cache::get(cache, "other"), Some(b"new"))
  assert_eq(cache.size(), 2)
}

///|
async test "TTL lasts a full second across an elapsed-clock second boundary" {
  let now = @ref.Ref(12_999L)
  let cache = Lru::with_clock(2, () => now.val)
  Cache::set(cache, "item", b"data", ttl_s=1L)
  now.val = 13_000L
  assert_eq(Cache::get(cache, "item"), Some(b"data"))
  now.val = 13_998L
  assert_eq(cache.size(), 1)
  assert_eq(Cache::get(cache, "item"), Some(b"data"))
  now.val = 13_999L
  assert_eq(cache.size(), 0)
  assert_eq(Cache::get(cache, "item"), None)
}

///|
async test "an unavailable elapsed clock does not serve or store timed data" {
  let now = @ref.Ref(500L)
  let cache = Lru::with_clock(4, () => now.val)
  Cache::set(cache, "timed", b"valid", ttl_s=1L)
  Cache::set(cache, "replace", b"old", ttl_s=0L)
  Cache::set(cache, "permanent", b"keep", ttl_s=0L)
  now.val = -1L
  assert_eq(cache.size(), 2)
  assert_eq(Cache::get(cache, "timed"), None)
  Cache::set(cache, "replace", b"new", ttl_s=1L)
  Cache::set(cache, "new", b"timed", ttl_s=1L)
  Cache::set(cache, "another", b"keep", ttl_s=0L)
  assert_eq(cache.size(), 2)
  assert_eq(Cache::get(cache, "permanent"), Some(b"keep"))
  now.val = 600L
  assert_eq(Cache::get(cache, "timed"), None)
  assert_eq(Cache::get(cache, "replace"), None)
  assert_eq(Cache::get(cache, "new"), None)
  assert_eq(Cache::get(cache, "another"), Some(b"keep"))
}

///|
async test "a permanent write reclaims an unverifiable timed slot first" {
  let now = @ref.Ref(500L)
  let cache = Lru::with_clock(2, () => now.val)
  Cache::set(cache, "older", b"keep", ttl_s=0L)
  Cache::set(cache, "newer", b"timed", ttl_s=1L)
  now.val = -1L
  Cache::set(cache, "replacement", b"keep", ttl_s=0L)
  assert_eq(Cache::get(cache, "older"), Some(b"keep"))
  assert_eq(Cache::get(cache, "newer"), None)
  assert_eq(Cache::get(cache, "replacement"), Some(b"keep"))
}
