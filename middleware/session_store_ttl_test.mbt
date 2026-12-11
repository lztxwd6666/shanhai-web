///|
/// The store's lifetime is configurable, and only a positive value is
/// accepted: the cache reads a non-positive `ttl_s` as "never expires" while
/// a browser reads a non-positive `Max-Age` as "delete now", so a
/// non-positive lifetime would leave a server record nothing can reclaim.

///|
/// A cache that records what the middleware asked it to write, so a test can
/// assert on the lifetime that actually reached the backend.
struct RecordingCache {
  entries : Map[String, Bytes]
  mut sets : Int32
  mut last_ttl_s : Int64
}

///|
fn RecordingCache::new() -> RecordingCache {
  { entries: Map([]), sets: 0, last_ttl_s: 0L, }
}

///|
pub impl @cache.Cache for RecordingCache with fn get(self, key) {
  self.entries.get(key)
}

///|
pub impl @cache.Cache for RecordingCache with fn set(self, key, value, ttl_s~) {
  self.entries[key] = value
  self.sets = self.sets + 1
  self.last_ttl_s = ttl_s
}

///|
pub impl @cache.Cache for RecordingCache with fn delete(self, key) {
  self.entries.remove(key)
}

///|
fn ttl_request() -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
fn ttl_write_service() -> @web.Service {
  @web.Service::new("write", r => {
    r.extensions().set(SESSION_NEW_KEY, "user=ada")
    @web.Response::text("ok")
  })
}

///|
/// `default().ttl(60L)` — a `SessionStoreConfig` cannot be compared with
/// `assert_eq` (no `Eq`/`Debug`), so the `Some` case is unpacked by `match`
/// and the `None` case asserted with `is None`.
test "ttl accepts a positive lifetime" {
  match SessionStoreConfig::default().ttl(60L) {
    Some(config) => {
      assert_eq(config.ttl_s, 60L)
      // The rest of the configuration is carried over unchanged.
      assert_eq(config.cookie, "shanhai.store")
      assert_true(config.secure)
    }
    None => fail("a positive lifetime should be accepted")
  }
}

///|
test "ttl rejects zero" {
  assert_true(SessionStoreConfig::default().ttl(0L) is None)
}

///|
test "ttl rejects a negative lifetime" {
  assert_true(SessionStoreConfig::default().ttl(-1L) is None)
}

///|
test "the default ttl is positive" {
  assert_eq(SessionStoreConfig::default().ttl_s, 3600L)
}

///|
async test "the configured ttl reaches the cache write" {
  let cache = RecordingCache::new()
  let config = match SessionStoreConfig::default().ttl(60L) {
    Some(config) => config
    None => fail("a positive lifetime should be accepted")
  }
  let layer = session_store(cache, config~)
  let res = (layer.func)(ttl_request(), ttl_write_service())
  // The middleware issued a cookie, so the write happened.
  assert_eq(res.cookies().length(), 1)
  assert_eq(cache.sets, 1)
  assert_eq(cache.last_ttl_s, 60L)
}

///|
async test "the session cookie carries the configured max-age" {
  let cache = RecordingCache::new()
  let config = match SessionStoreConfig::default().ttl(60L) {
    Some(config) => config
    None => fail("a positive lifetime should be accepted")
  }
  let layer = session_store(cache, config~)
  let res = (layer.func)(ttl_request(), ttl_write_service())
  let cookie = match res.cookies() {
    [cookie] => cookie
    _ => fail("expected exactly one Set-Cookie")
  }
  assert_true(cookie.contains("Max-Age=60"), msg=cookie)
}
