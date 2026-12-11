///|
/// `SESSION_ID_KEY` names the session a request was loaded under. It is set
/// only for a store request whose cookie carried a well-formed id that
/// resolved to a live record, and the signed backend never sets it.
///
/// Every assertion runs after the layer returns: an assert inside a handler
/// raises, and `Service::call_or_error` turns a handler raise into a 500
/// response, so an in-handler assertion can never fail the test.

///|
fn id_request(cookie : String) -> @web.Request {
  let headers = @http.Headers::new()
  headers.add("Cookie", cookie)
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
fn id_seen_service() -> @web.Service {
  @web.Service::new("seen", r => {
    // The observation goes in the body; the assertion waits for the caller.
    @web.Response::text(r.extensions().get(SESSION_ID_KEY).unwrap_or("none"))
  })
}

///|
async test "a live session exposes its id" {
  let cache = @cache.Lru::new(capacity=8)
  let sid = "0123456789abcdef0123456789abcdef"
  @cache.Cache::set(cache, "shanhai:sid:" + sid, b"user=ada", ttl_s=60L) catch {
    _ => fail("seed")
  }
  let layer = session_store(cache)
  let res = (layer.func)(id_request("shanhai.store=" + sid), id_seen_service())
  let body = @utf8.decode_lossy(res.inner().body().bytes_of())
  assert_eq(body, sid)
}

///|
/// A cache whose read always fails, to prove a store error reads as a miss.
struct FailingCache {}

///|
pub impl @cache.Cache for FailingCache with fn get(_self, _key) {
  raise @web.HttpError::Internal("cache unavailable")
}

///|
pub impl @cache.Cache for FailingCache with fn set(_self, _key, _value, ttl_s~) {
  ignore(ttl_s)
}

///|
pub impl @cache.Cache for FailingCache with fn delete(_self, _key) {
  ()
}

///|
async test "an unknown session exposes no id" {
  // A well-formed id with no record behind it.
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  let sid = "ffffffffffffffffffffffffffffffff"
  let res = (layer.func)(id_request("shanhai.store=" + sid), id_seen_service())
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "none")
  // The signed backend never sets the key: its cookie has no id to name.
  let config = SessionConfig::new(secret=@utf8.encode("0123456789abcdef"))
  let signed = sign_cookie(config, @utf8.encode("user=ada"))
  let signed_layer = session(config~)
  let signed_res = (signed_layer.func)(
    id_request("shanhai.store=" + signed),
    id_seen_service(),
  )
  assert_eq(@utf8.decode_lossy(signed_res.inner().body().bytes_of()), "none")
  // A cache whose read raises reads as a miss: the id is never exposed.
  let failing_layer = session_store(FailingCache::{ })
  let failing_res = (failing_layer.func)(
    id_request("shanhai.store=" + sid),
    id_seen_service(),
  )
  assert_eq(@utf8.decode_lossy(failing_res.inner().body().bytes_of()), "none")
}

///|
async test "a malformed id exposes no id" {
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  // Too short, an illegal character in a 32-character id, and past the
  // 128-character upper bound: each fails the shape gate before any lookup.
  let malformed = ["short", "0123456789abcdef0123456789abc:ef", "a".repeat(129)]
  for sid in malformed {
    let res = (layer.func)(
      id_request("shanhai.store=" + sid),
      id_seen_service(),
    )
    assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "none")
  }
}
