///|
/// A Redis-backed cache for a multi-process deployment.
///
/// Keys are prefixed so several applications can share one Redis without
/// colliding, and the prefix carries a schema version: bumping it invalidates
/// every old entry without a `FLUSHDB`, which is the difference between a
/// deploy and an outage on a shared server.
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
  { conn, prefix: prefix + ":v1:", }
}

///|
fn RedisCache::key(self : RedisCache, key : String) -> String {
  self.prefix + key
}

///|
pub impl Cache for RedisCache with fn get(self, key) {
  let value = @redis.get(self.conn, self.key(key)) catch { _ => return None }
  match value {
    Some(v) => Some(@utf8.encode(v))
    None => None
  }
}

///|
pub impl Cache for RedisCache with fn set(self, key, value, ttl_s~) {
  let text = @utf8.decode_lossy(value)
  if ttl_s > 0L {
    @redis.set(self.conn, self.key(key), text, ex=ttl_s)
  } else {
    @redis.set(self.conn, self.key(key), text)
  }
}

///|
pub impl Cache for RedisCache with fn delete(self, key) {
  ignore(@redis.del(self.conn, [self.key(key)]) catch { _ => 0L })
}
