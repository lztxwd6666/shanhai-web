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
    Some(v) => decode_value(v)
    None => None
  }
}

///|
pub impl Cache for RedisCache with fn set(self, key, value, ttl_s~) {
  // W16: store base64, not a lossy UTF-8 decode. `decode_lossy` replaced every
  // invalid byte with U+FFFD, so a binary cache value came back different from
  // what was stored.
  let text = encode_value(value)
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

// ---------------------------------------------------------------------------
// Value encoding (W16)
// ---------------------------------------------------------------------------

///|
/// The prefix that marks a base64-encoded value.
///
/// Redis strings are binary-safe, but the `@redis` API exposes `SET`/`GET` as
/// `String`, and the old cache round-tripped bytes through
/// `@utf8.decode_lossy` — which replaces every invalid sequence with U+FFFD, so
/// `Cache::get` returned *different bytes* than were stored. Base64 is lossless
/// and keeps the value plain ASCII on the wire.
const VALUE_PREFIX : String = "b64:"

///|
/// Encode a cache value for storage.
fn encode_value(value : BytesView) -> String {
  VALUE_PREFIX + @base64.encode(value, padding=true)
}

///|
/// Decode a stored value, or `None` when it is corrupt.
///
/// A value without the prefix was written by an older Shanhai that stored raw
/// UTF-8; it is decoded as-is for compatibility. A prefixed value that fails
/// to decode is a miss, never mangled bytes.
fn decode_value(text : String) -> Bytes? {
  if !text.has_prefix(VALUE_PREFIX) {
    return Some(@utf8.encode(text))
  }
  Some(
    @base64.decode(text[VALUE_PREFIX.length():], ignore_whitespace=false) catch {
      _ => return None
    },
  )
}

///|
test "cache values round-trip arbitrary bytes" {
  // Every byte value, including the ones that are invalid UTF-8 on their own.
  let raw = FixedArray::make(256, b'\x00')
  for i in 0..<256 {
    raw[i] = i.to_byte()
  }
  let bytes = Bytes::from_array(raw)
  let stored = encode_value(bytes)
  assert_eq(decode_value(stored), Some(bytes))
}

///|
test "the encoded form is ASCII and prefixed" {
  let stored = encode_value(b"\x00\xff\xfe")
  assert_true(stored.has_prefix(VALUE_PREFIX), msg=stored)
  assert_true(stored.length() > VALUE_PREFIX.length())
  for i in 0..<stored.length() {
    let c = stored.code_unit_at(i)
    assert_true(c > 0 && c < 0x80, msg="non-ASCII byte in stored value")
  }
}

///|
test "a corrupt prefixed value is a miss, not mangled bytes" {
  assert_eq(decode_value("b64:not!valid!base64"), None)
}

///|
test "an empty value round-trips" {
  assert_eq(decode_value(encode_value(b"")), Some(b""))
}
