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
    // The stored form is base64, so every byte survives. Decoding is lossless:
    // a value that is not valid base64 is not one this backend wrote.
    Some(v) => {
      let bytes = @base64.decode(v, ignore_whitespace=false) catch {
        _ => return None
      }
      Some(bytes)
    }
    None => None
  }
}

///|
pub impl Cache for RedisCache with fn set(self, key, value, ttl_s~) {
  // A cache value is `Bytes`, and a `Bytes` value need not be UTF-8. The old
  // code ran `decode_lossy` and stored the text, so a binary value came back
  // with U+FFFD where its bytes had been — the LRU backend kept the bytes and
  // this one silently corrupted them. Base64 keeps every byte.
  let text = @base64.encode(value, padding=false)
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
