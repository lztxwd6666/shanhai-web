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
  { cookie: "shanhai.sid", ttl_s: 3600L, secure: true, }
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
      let loaded = cache.get(sid) catch { _ => None }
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
          cache.delete(previous) catch {
            _ => ()
          }
        }
      None => ()
    }
    cache.set(fresh, @utf8.encode(value), ttl_s=config.ttl_s) catch {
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
  assert_true(res.cookies()[0].has_prefix("shanhai.sid="))
}

///|
async test "a returning client reads its session" {
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  // Seed the store as if the first request had written it.
  @cache.Cache::set(
    cache,
    "0123456789abcdef0123456789abcdef",
    b"user=ada",
    ttl_s=60L,
  ) catch {
    _ => fail("seed")
  }
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.sid=0123456789abcdef0123456789abcdef")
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
