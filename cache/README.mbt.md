# shanhai/cache

A cache trait with two backends: a bounded in-process LRU and Redis.

```moonbit nocheck
///|
let cache = Lru::new(capacity=2048)

///|
let html = get_or_load(cache, "page:home", ttl_s=30L, async fn() {
  render_home()
})
```

## Backends

| Backend | Use when |
|---|---|
| `Lru` | one process, bounded memory, no network hop |
| `RedisCache` | several processes or hosts sharing state |

`RedisCache` prefixes every key with `<prefix>:v1:`. The version is compiled
in, so a deployment can only change it by editing the package; the prefix is
the per-deployment knob. When that version is bumped, every entry becomes
unreachable without a `FLUSHDB`, which matters when the Redis is shared.

## Semantics

- `get` returns `None` on a miss; `set` takes a TTL in seconds (`0` = no expiry).
- `get_or_load` runs the loader only on a miss. Stampede protection across
  processes is a lock, not a cache concern; `@redis.set_nx_px` is the primitive.
- `Lru` is bounded by entry count and evicts least-recently-used. Like Redis,
  it takes TTLs in seconds. The local cache measures wall time to millisecond
  precision, so writing just before the next whole second does not shorten the
  entry's lifetime.

## Wiring it into a handler

The cache is a dependency, so it arrives through the route factory:

```moonbit nocheck
///|
fn routes(cache : &Cache) -> @web.App {
  ...
}
```
