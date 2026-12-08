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
}

///|
struct Entry {
  mut value : Bytes
  /// Expiry in the cache's clock, or 0 for none.
  mut expires_at : Int64
  mut last_used : Int64
}

///|
pub fn Lru::new(capacity~ : Int32 = 1024) -> Lru {
  { capacity, entries: Map([]), clock: 0L, }
}

///|
/// Wall-clock seconds since the epoch.
fn now_seconds() -> Int64 {
  @util.now_millis() / 1000L
}

///|
fn Lru::tick(self : Lru) -> Int64 {
  self.clock = self.clock + 1L
  self.clock
}

///|
pub impl Cache for Lru with fn get(self, key) {
  match self.entries.get(key) {
    None => None
    Some(entry) =>
      if entry.expires_at != 0L && entry.expires_at <= now_seconds() {
        self.entries.remove(key)
        None
      } else {
        entry.last_used = self.tick()
        Some(entry.value)
      }
  }
}

///|
pub impl Cache for Lru with fn set(self, key, value, ttl_s~) {
  // The `Cache` contract says `ttl_s` is seconds. Expiry is compared against
  // wall-clock seconds; the logical `clock` is only the LRU ordering. The old
  // code added `ttl_s` to the tick counter, so a "3600 second" session lived
  // 3600 cache operations — minutes under load, or forever on an idle server —
  // while the Redis backend honoured real seconds.
  let expires_at = if ttl_s <= 0L { 0L } else { now_seconds() + ttl_s }
  let now = self.tick()
  match self.entries.get(key) {
    Some(entry) => {
      entry.value = value
      entry.expires_at = expires_at
      entry.last_used = now
    }
    None => {
      if self.entries.length() >= self.capacity {
        self.evict_one()
      }
      self.entries[key] = { value, expires_at, last_used: now, }
    }
  }
}

///|
pub impl Cache for Lru with fn delete(self, key) {
  self.entries.remove(key)
}

///|
/// Drop the least-recently-used entry.
fn Lru::evict_one(self : Lru) -> Unit {
  let mut victim : String? = None
  let mut oldest = 9223372036854775807L
  for pair in self.entries {
    let (k, entry) = pair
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
/// The number of live entries.
pub fn Lru::size(self : Lru) -> Int32 {
  self.entries.length()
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
async test "ttl is wall-clock seconds, not operations" {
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
