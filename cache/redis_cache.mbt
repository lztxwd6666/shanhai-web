///|
/// A Redis-backed cache for a multi-process deployment.
///
/// Keys are prefixed so several applications can share one Redis without
/// colliding, and the prefix carries a schema version: bumping it invalidates
/// every old entry without a `FLUSHDB`, which is the difference between a
/// deploy and an outage on a shared server.
///
/// The cache wraps one connection, and one connection carries one request at a
/// time. Do not share an instance across concurrent requests: build one per
/// request from a `@redis.Pool`, and return the connection when the request
/// ends.
pub struct RedisCache {
  conn : @redis.Conn
  prefix : String
}

///|
/// Build a cache over an existing connection.
pub fn RedisCache::new(
  conn : @redis.Conn,
  prefix~ : String = "app",
) -> RedisCache {
  { conn, prefix: redis_cache_namespace(prefix), }
}

///|
fn redis_cache_namespace(prefix : String) -> String {
  prefix + ":v1:"
}

///|
fn redis_cache_key(versioned_prefix : String, key : String) -> String {
  versioned_prefix + key
}

///|
fn RedisCache::key(self : RedisCache, key : String) -> String {
  redis_cache_key(self.prefix, key)
}

///|
pub impl Cache for RedisCache with fn get(self, key) {
  // `@redis.get` decodes the bulk reply as text, which replaces every invalid
  // UTF-8 byte with U+FFFD. Cache values are bytes, so read the raw bulk reply.
  let cmd = redis_cache_get_command(self.key(key))
  let reply = self.conn.call(cmd) catch { _ => return None }
  match reply {
    @redis.Reply::Bulk(value) => Some(value)
    _ => None
  }
}

///|
/// Read one Redis cache key, distinguishing an absent key from a failed read.
/// Values are returned as raw bytes. Connection and reply errors propagate.
pub async fn RedisCache::get_checked(
  self : RedisCache,
  key : String,
) -> Bytes? raise @redis.RedisError {
  let reply = self.conn.call(redis_cache_get_command(self.key(key)))
  check_redis_cache_get_reply(reply)
}

///|
fn redis_cache_get_command(key : String) -> @redis.Command {
  @redis.Command::from_bytes([@utf8.encode("GET"), @utf8.encode(key)])
}

///|
fn check_redis_cache_get_reply(
  reply : @redis.Reply,
) -> Bytes? raise @redis.RedisError {
  match reply {
    @redis.Reply::Bulk(value) => Some(value)
    @redis.Reply::Nil => None
    _ => raise @redis.RedisError::Protocol("unexpected reply to single-key GET")
  }
}

///|
pub impl Cache for RedisCache with fn set(self, key, value, ttl_s~) {
  // The value goes on the wire as-is: decoding it to text and re-encoding
  // would corrupt any byte that is not valid UTF-8.
  let args : Array[Bytes] = if ttl_s > 0L {
    [
      @utf8.encode("SET"),
      @utf8.encode(self.key(key)),
      value,
      @utf8.encode("EX"),
      @utf8.encode(ttl_s.to_string()),
    ]
  } else {
    [@utf8.encode("SET"), @utf8.encode(self.key(key)), value]
  }
  self.conn.exec(@redis.Command::from_bytes(args))
}

///|
pub impl Cache for RedisCache with fn delete(self, key) {
  ignore(@redis.del(self.conn, [self.key(key)]) catch { _ => 0L })
}

///|
/// Delete one Redis cache key and report whether it existed.
/// False means already absent. Errors are not retried: after a transport
/// failure the key may or may not have been deleted.
pub async fn RedisCache::delete_checked(
  self : RedisCache,
  key : String,
) -> Bool raise @redis.RedisError {
  let reply = self.conn.call(redis_cache_delete_command(self.key(key)))
  check_redis_cache_delete_reply(reply)
}

///|
fn redis_cache_delete_command(key : String) -> @redis.Command {
  @redis.Command::new(["DEL", key[:]])
}

///|
fn check_redis_cache_delete_reply(
  reply : @redis.Reply,
) -> Bool raise @redis.RedisError {
  match reply {
    @redis.Reply::Integer(0L) => false
    @redis.Reply::Integer(1L) => true
    _ => raise @redis.RedisError::Protocol("unexpected reply to single-key DEL")
  }
}
