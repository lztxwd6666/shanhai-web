///|
/// A server-side session store.
///
/// The signed-cookie session keeps state on the client, which is stateless but
/// means the payload is visible and capped by the cookie size. A store keeps an
/// opaque id on the client and the data on the server: logging out is a delete,
/// and the payload can be large.
///
/// The `Cache` trait is the store, so an LRU and Redis both work with no new
/// abstraction.
pub struct SessionStoreConfig {
  /// Cookie name.
  cookie : String
  /// Lifetime in seconds.
  ttl_s : Int64
  /// `Secure` attribute.
  secure : Bool
}

///|
pub fn SessionStoreConfig::default() -> SessionStoreConfig {
  // A distinct name from the signed-cookie `session` middleware. Both used
  // `shanhai.sid`, and their value formats are mutually invalid: the signed
  // cookie contains '.', which `valid_session_id` rejects, and each wrote its
  // own Set-Cookie. Mounting both therefore made sessions fail at random with
  // last-wins, while the docs called the two interchangeable.
  { cookie: "shanhai.store", ttl_s: 3600L, secure: true, }
}

///|
/// The cache key for a session id.
///
/// Namespacing keeps a client-chosen id from colliding with an application
/// cache entry in a store both share.
fn store_key(sid : StringView) -> String {
  "shanhai:sid:" + sid.to_owned()
}

///|
/// The store middleware.
///
/// It reads the id from the cookie, resolves the payload from the cache into
/// `extensions["session"]`, and on the way out persists anything a handler wrote
/// to `extensions["session-new"]` under the same id — creating one when the
/// client had none.
pub fn[C : @cache.Cache] session_store(
  cache : C,
  config~ : SessionStoreConfig = SessionStoreConfig::default(),
) -> @web.Layer {
  @web.Layer::new("session-store", (req, next) => {
    let presented = cookie_value(
      req.header("cookie").unwrap_or(""),
      config.cookie,
    )
    // Only an id of the expected shape may address the store: a client cannot
    // choose an arbitrary cache key (or a short, guessable one).
    let id = match presented {
      Some(sid) if valid_session_id(sid) => Some(sid)
      _ => None
    }
    // Load the session, if any, so a handler can read it before writing.
    if id is Some(sid) {
      let loaded = cache.get(store_key(sid)) catch { _ => None }
      if loaded is Some(bytes) {
        req.extensions().set(SESSION_KEY, @utf8.decode_lossy(bytes))
      }
    }
    let response = next.call_or_error(req)
    let value = match req.extensions().get(SESSION_NEW_KEY) {
      Some(v) => v
      None => return response
    }
    // Always mint a fresh id when the session is written. Reusing a
    // client-supplied id would let an attacker who planted the cookie fix the
    // victim's session to an id it knows (session fixation).
    let fresh = match @util.random_token(32) {
      Some(fresh) => fresh
      // Without randomness a new session must not be created at all.
      None => return response
    }
    match id {
      Some(previous) =>
        if previous != fresh {
          cache.delete(store_key(previous)) catch {
            _ => ()
          }
        }
      None => ()
    }
    cache.set(store_key(fresh), @utf8.encode(value), ttl_s=config.ttl_s) catch {
      _ => return response
    }
    response.set_cookie(
      @http.Cookie::{
        name: config.cookie,
        value: fresh,
        path: Some("/"),
        domain: None,
        expires: None,
        max_age: Some(config.ttl_s),
        secure: config.secure,
        http_only: true,
        same_site: Some("Lax"),
      }.to_set_cookie(),
    )
  })
}

///|
/// Whether an id has the shape this middleware mints: at least 32 URL-safe
/// characters. Anything else is ignored rather than used as a cache key.
fn valid_session_id(id : StringView) -> Bool {
  if id.length() < 32 || id.length() > 128 {
    return false
  }
  for c in id {
    match c {
      'A'..<='Z' | 'a'..<='z' | '0'..<='9' | '-' | '_' => ()
      _ => return false
    }
  }
  true
}

///|
async test "a first write issues a session id" {
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", r => {
    r.extensions().set(SESSION_NEW_KEY, "user=ada")
    @web.Response::text("ok")
  })
  let res = (layer.func)(req, next)
  assert_eq(res.cookies().length(), 1)
  assert_true(res.cookies()[0].has_prefix("shanhai.store="))
}

///|
async test "a returning client reads its session" {
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  // Seed the store as if the first request had written it. The id has the
  // shape `random_token(32)` produces, and the key is namespaced.
  let sid = "0123456789abcdef0123456789abcdef"
  @cache.Cache::set(cache, store_key(sid), b"user=ada", ttl_s=60L) catch {
    _ => fail("seed")
  }
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.store=\{sid}")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", r => {
    let seen = r.extensions().get(SESSION_KEY).unwrap_or("missing")
    @web.Response::text(seen)
  })
  let res = (layer.func)(req, next)
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "user=ada")
}

///|
/// A client-chosen id with no session is not adopted (session fixation).
async test "an unknown client id is replaced, not adopted" {
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  let attacker_id = "ffffffffffffffffffffffffffffffff"
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.store=\{attacker_id}")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", r => {
    r.extensions().set("session-new", "user=victim")
    @web.Response::text("ok")
  })
  let res = (layer.func)(req, next)
  // The response must carry a freshly minted cookie, not the planted id.
  let cookie = match res.cookies() {
    [c] => c
    _ => fail("expected exactly one Set-Cookie")
  }
  assert_false(cookie.contains("=\{attacker_id}"), msg=cookie)
  // And nothing may be stored under the planted id.
  let planted = @cache.Cache::get(cache, store_key(attacker_id)) catch {
    _ => None
  }
  assert_eq(planted, None)
}
