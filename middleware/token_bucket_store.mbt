///|
/// A bounded in-process store of independent token buckets. The caller owns
/// stable key selection, synchronization, time and entry removal. The store
/// does not evict automatically or coordinate across processes.
pub struct TokenBucketStore {
  priv buckets : Map[String, TokenBucket]
  max_entries : Int32
  capacity : UInt64
  interval : UInt64
}

///|
/// Create an empty store. Each new key starts with a full bucket. Invalid
/// bucket settings or a nonpositive entry bound return None.
pub fn TokenBucketStore::new(
  max_entries~ : Int32,
  capacity~ : UInt64,
  interval~ : UInt64,
) -> TokenBucketStore? {
  if max_entries <= 0 || capacity == 0UL || interval == 0UL {
    None
  } else {
    Some({ buckets: Map([]), max_entries, capacity, interval, })
  }
}

///|
/// Attempt one admission for a caller-provided key and tick. Some(false)
/// means that the key has no available token; None means no entry could be
/// allocated for a new key. Existing keys remain usable at the entry bound.
pub fn TokenBucketStore::take(
  self : TokenBucketStore,
  key : String,
  now~ : UInt64,
) -> Bool? {
  self.take_cost(key, now~, cost=1UL)
}

///|
/// Refill and charge a valid cost all at once. Invalid costs allocate no
/// entries, and an unaffordable valid cost never spends part of the balance.
fn TokenBucketStore::take_cost(
  self : TokenBucketStore,
  key : String,
  now~ : UInt64,
  cost~ : UInt64,
) -> Bool? {
  guard cost > 0UL && cost <= self.capacity else { return None }
  let bucket = match self.buckets.get(key) {
    Some(bucket) => bucket
    None => {
      guard self.buckets.length() < self.max_entries else { return None }
      guard TokenBucket::new(
          capacity=self.capacity,
          interval=self.interval,
          now~,
        )
        is Some(bucket) else {
        return None
      }
      bucket
    }
  }
  let (next, admitted) = bucket.take_cost(now~, cost~)
  self.buckets.set(key, next)
  Some(admitted)
}

///|
/// Forget a key and free one entry. Removing an absent key has no effect.
/// A later use of the same key starts over with a full bucket.
pub fn TokenBucketStore::remove(self : TokenBucketStore, key : String) -> Unit {
  self.buckets.remove(key)
}

///|
/// Remove entries whose quota has fully refilled at the given tick.
/// Call explicitly to free slots without resetting a partially used quota.
/// Backward ticks do not refill an entry. Recreating a removed bucket starts
/// a new refill schedule. This scans the bounded store once; callers own
/// timing and synchronization and no request triggers it automatically.
pub fn TokenBucketStore::reclaim_full(
  self : TokenBucketStore,
  now~ : UInt64,
) -> Int32 {
  let ready = []
  for key, bucket in self.buckets {
    if now >= bucket.last_tick &&
      (now - bucket.last_tick) / bucket.interval >=
      bucket.capacity - bucket.tokens {
      ready.push(key)
    }
  }
  for key in ready {
    self.buckets.remove(key)
  }
  ready.length()
}
