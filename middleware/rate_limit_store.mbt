///|
/// Apply a bounded token bucket store using the application's key and tick
/// callbacks. An exhausted bucket returns 429; lack of a slot for a new key
/// returns 503 rather than admitting it without accounting. No Retry-After
/// is inferred because clock units and entry retention belong to the caller.
/// This layer trusts no proxy headers on its own; place identity-based
/// policies after authentication. Sharing the store across execution
/// contexts requires caller-owned synchronization.
pub fn rate_limit_store(
  store~ : TokenBucketStore,
  key~ : (@web.Request) -> String,
  now~ : () -> UInt64,
) -> @web.Layer {
  @web.Layer::new("rate_limit_store", (req, next) => {
    let bucket_key = key(req)
    let tick = now()
    match store.take(bucket_key, now=tick) {
      Some(true) => next.call_or_error(req)
      Some(false) => @web.Response::text("too many requests").status(429)
      None => @web.Response::text("service unavailable").status(503)
    }
  })
}
