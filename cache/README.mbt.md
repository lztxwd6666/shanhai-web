# shanhai/cache

A cache trait with two backends: a bounded in-process LRU and Redis.

The cache stores bytes. If your renderer returns a `String`, encode it in
the loader. Decode the cached bytes only if the caller needs text.

```mbt check
///|
fn render_home() -> String {
  "<h1>Café</h1>"
}

///|
async test "cache a page from a text renderer" {
  let cache = @cache.Lru::new(capacity=2048)
  let page = @cache.get_or_load(cache, "page:home", ttl_s=30L, () => {
    @utf8.encode(render_home())
  })
  assert_eq(@utf8.decode(page), "<h1>Café</h1>")

  let hit = @cache.get_or_load(cache, "page:home", ttl_s=30L, () => {
    fail("a cached page does not call the renderer")
  })
  assert_eq(hit, page)
}
```

## Backends

| Backend | Targets | Use when |
|---|---|---|
| `Lru` | native, `wasm` | entries stay inside one process or Wasm instance, no network hop |
| `RedisCache` | native only | several processes or hosts share state |

A Wasm consumer imports the same `lztxwd6666/shanhai-web/cache` package for
`Cache`, `Lru`, and both read-through helpers. TTLs and asynchronous loaders
need the MoonBit runtime's monotonic clock and async host support, as provided
by `moon run --target wasm`. No Redis client or socket transport is imported
on this target. From a Git checkout, reproduce a cold render, a cache hit,
a refresh after expiry, and eviction after a cancelled hit with
`python3 -B scripts/check_local_consumer.py --wasm-cache`.

`RedisCache` prefixes every key with `<prefix>:v1:`. The version is compiled
in, so a deployment can only change it by editing the package; the prefix is
the per-deployment knob. When that version is bumped, every entry becomes
unreachable without a `FLUSHDB`, which matters when the Redis is shared.

Use `RedisCache::delete_checked` when invalidation must be confirmed. It
returns `true` when Redis removed the key and `false` when the key was already
absent. A connection or reply error is propagated; after a transport failure
the deletion may still have taken effect, and the method does not retry.
The existing `Cache::delete` for Redis remains best-effort.

Use `RedisCache::get_checked` when a failed lookup must be distinguished
from a cache miss. It returns `None` only when Redis reports the key absent,
returns stored bytes unchanged (including empty values), and propagates
connection or reply errors without retrying. The generic `Cache::get` on
Redis remains best-effort and treats failures as misses.

## Semantics

- `get` returns `None` on a miss; `set` takes a TTL in seconds (`0` = no expiry).
- `get_or_load` runs the loader when that call sees a miss. It does not
  coalesce overlapping misses (single-flight) or acquire a distributed lock.
  Two calls for the same missing key can both run the loader, even when
  they share one in-process `Lru`. If duplicate work matters, coordinate
  those calls separately.
- Use `get_or_load_optional` for a lookup that may return `None`. It stores
  only `Some(bytes)`, including empty bytes; a later miss can retry an absent
  lookup. Cache and loader errors propagate as with `get_or_load`.
- A caller already being cancelled does not start a cache read or make an
  LRU entry more recent. Cache-aside helpers also preserve pending
  cancellation after a read, loader, or write finishes cleanup. A cancelled
  read or loader does not start the next stage; this does not roll back a
  write already in progress.
- `Lru` is bounded by entry count and evicts least-recently-used. Like Redis,
  it takes TTLs in seconds. The local cache measures elapsed time to millisecond
  precision, so wall-clock corrections and crossing a whole-second boundary do
  not change the lifetime. Suspend behavior follows the platform clock.
  If the clock reports an invalid elapsed reading, timed entries are not
  served or stored. Entries without a TTL still work.

## Overlapping misses

This test holds each loader open until both calls have entered it. A later
call then reads the cached value without starting its loader.

```mbt check
///|
async test "overlapping cache misses can both run the loader" {
  let cache = @cache.Lru::new(capacity=4)
  let started = @async.Queue(kind=Unbounded)
  let release = @async.Queue(kind=Unbounded)
  let load = async fn() {
    started.put(())
    release.get()
    b"<p>Home</p>"
  }
  @async.with_timeout(2000, () => {
    @async.with_task_group(group => {
      let first = group.spawn(() => {
        @cache.get_or_load(cache, "page:home", ttl_s=30L, load)
      })
      started.get()
      let second = group.spawn(() => {
        @cache.get_or_load(cache, "page:home", ttl_s=30L, load)
      })
      started.get()
      release.put(())
      release.put(())
      assert_eq(first.wait(), b"<p>Home</p>")
      assert_eq(second.wait(), b"<p>Home</p>")
    })
  })
  let hit = @cache.get_or_load(cache, "page:home", ttl_s=30L, () => {
    fail("a later hit must not run the loader")
  })
  assert_eq(hit, b"<p>Home</p>")
}
```

## Wiring it into a handler

The cache is a dependency, so it arrives through the route factory:

```moonbit nocheck
///|
fn routes(cache : &Cache) -> @web.App {
  ...
}
```
