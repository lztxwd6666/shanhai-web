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
  rate_limit_store_by("rate_limit_store", store, req => Some(key(req)), now, _ => {
    1UL
  })
}

///|
/// Limit by an identity set in request extensions by earlier authentication.
/// A missing identity returns 403 without consulting the clock or store.
/// Authentication still owns any 401 challenge. Use the same extension key
/// as the authenticator and the same ownership rules as rate_limit_store.
/// An optional application-owned cost defaults to one token. A valid cost is
/// charged in full or not at all; zero or costs above capacity return 503
/// without allocating or spending a bucket. Insufficient quota returns 429.
pub fn rate_limit_identity(
  store~ : TokenBucketStore,
  now~ : () -> UInt64,
  key~ : String = "identity",
  cost~ : (@web.Request) -> UInt64 = _ => 1UL,
) -> @web.Layer {
  rate_limit_store_by(
    "rate_limit_identity",
    store,
    req => identity(req, key~),
    now,
    cost,
  )
}

///|
fn rate_limit_store_by(
  name : String,
  store : TokenBucketStore,
  key : (@web.Request) -> String?,
  now : () -> UInt64,
  cost : (@web.Request) -> UInt64,
) -> @web.Layer {
  @web.Layer::new(name, (req, next) => {
    guard key(req) is Some(bucket_key) else {
      return @web.Response::text("forbidden").status(403)
    }
    let charge = cost(req)
    let tick = now()
    match store.take_cost(bucket_key, now=tick, cost=charge) {
      Some(true) => next.call_or_error(req)
      Some(false) => @web.Response::text("too many requests").status(429)
      None => @web.Response::text("service unavailable").status(503)
    }
  })
}
