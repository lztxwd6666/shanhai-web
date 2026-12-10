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
  { conn, prefix: prefix + ":v1:", }
}

///|
fn RedisCache::key(self : RedisCache, key : String) -> String {
  self.prefix + key
}

///|
pub impl Cache for RedisCache with fn get(self, key) {
  // `@redis.get` decodes the bulk reply as text, which replaces every invalid
  // UTF-8 byte with U+FFFD. Cache values are bytes, so read the raw bulk reply.
  let cmd = @redis.Command::from_bytes([
    @utf8.encode("GET"),
    @utf8.encode(self.key(key)),
  ])
  let reply = self.conn.call(cmd) catch { _ => return None }
  match reply {
    @redis.Reply::Bulk(value) => Some(value)
    _ => None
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
