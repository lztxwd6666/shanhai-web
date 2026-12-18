///|
/// What an application should do when the shared Redis limiter cannot make a
/// decision (connection failure, timeout, protocol error). The default rejects
/// with 503; Allow opts into fail-open for availability-sensitive routes.
pub(all) enum RateLimitBackendFailure {
  Reject
  Allow
}

///|
/// A fixed-window limiter stored in Redis, keyed by the application's key
/// callback. One window allows at most `limit` requests and starts on the
/// first admitted request. A denied request returns 429 with Retry-After in
/// whole seconds derived from the remaining window; the Redis script performs
/// INCR/PEXPIRE/PTTL atomically. The callback's key is prefixed verbatim; keep
/// the prefix unique per limit if limits differ. Returns None for a
/// nonpositive limit or window, or an empty prefix.
pub fn redis_rate_limit(
  pool~ : @redis.Pool,
  limit~ : Int64,
  window_ms~ : Int64,
  key~ : (@web.Request) -> String,
  prefix~ : String = "shanhai:rate:",
  failure~ : RateLimitBackendFailure = Reject,
) -> @web.Layer? {
  if limit <= 0L || window_ms <= 0L || prefix.is_empty() {
    return None
  }
  Some(
    redis_rate_limit_layer(
      pool,
      limit,
      window_ms,
      req => Some(key(req)),
      prefix,
      failure,
      "redis_rate_limit",
    ),
  )
}

///|
/// The same fixed-window limiter keyed by the authenticated identity extension.
/// A missing identity returns 403 without contacting Redis or the clock, just
/// like the in-process identity limiter. Install after authentication.
pub fn redis_rate_limit_identity(
  pool~ : @redis.Pool,
  limit~ : Int64,
  window_ms~ : Int64,
  key~ : String = "identity",
  prefix~ : String = "shanhai:rate:",
  failure~ : RateLimitBackendFailure = Reject,
) -> @web.Layer? {
  if limit <= 0L || window_ms <= 0L || prefix.is_empty() {
    return None
  }
  Some(
    redis_rate_limit_layer(
      pool,
      limit,
      window_ms,
      req => identity(req, key~),
      prefix,
      failure,
      "redis_rate_limit_identity",
    ),
  )
}

///|
let redis_rate_limit_script : String = "local n = redis.call('INCR', KEYS[1])\n" +
  "if n == 1 then\n" +
  "  redis.call('PEXPIRE', KEYS[1], ARGV[1])\n" +
  "end\n" +
  "if n > tonumber(ARGV[2]) then\n" +
  "  local ttl = redis.call('PTTL', KEYS[1])\n" +
  "  if ttl < 1 then ttl = tonumber(ARGV[1]) end\n" +
  "  return ttl\n" +
  "end\n" +
  "return 0\n"

///|
async fn eval_rate_limit_script(
  conn : @redis.Conn,
  bucket_key : String,
  window_text : String,
  limit_text : String,
) -> @redis.Reply raise @redis.RedisError {
  conn.call(
    @redis.Command::new([
      "EVAL", redis_rate_limit_script, "1", bucket_key, window_text, limit_text,
    ]),
  )
}

///|
async fn redis_rate_limit_hit(
  pool : @redis.Pool,
  bucket_key : String,
  limit : Int64,
  window_ms : Int64,
) -> Int64 raise @redis.PoolError {
  let window_text = window_ms.to_string()
  let limit_text = limit.to_string()
  let reply = pool.run(conn => {
    eval_rate_limit_script(conn, bucket_key, window_text, limit_text)
  })
  match reply {
    @redis.Reply::Integer(ms) if ms >= 0L => ms
    _ =>
      raise @redis.PoolError::Open(
        @redis.RedisError::Protocol("unexpected rate limit reply"),
      )
  }
}

///|
fn redis_rate_limit_layer(
  pool : @redis.Pool,
  limit : Int64,
  window_ms : Int64,
  key : (@web.Request) -> String?,
  prefix : String,
  failure : RateLimitBackendFailure,
  name : String,
) -> @web.Layer {
  @web.Layer::new(name, (req, next) => {
    guard key(req) is Some(bucket_key) else {
      return @web.Response::text("forbidden").status(403)
    }
    let retry_ms : Int64? = Some(
      redis_rate_limit_hit(pool, prefix + bucket_key, limit, window_ms),
    ) catch {
      _ => None
    }
    match retry_ms {
      None =>
        match failure {
          Allow => next.call_or_error(req)
          Reject => @web.Response::text("service unavailable").status(503)
        }
      Some(ms) if ms > 0L => {
        let seconds = (ms - 1L) / 1000L + 1L
        @web.Response::text("too many requests")
        .status(429)
        .header("Retry-After", seconds.to_string())
      }
      Some(_) => next.call_or_error(req)
    }
  })
}
