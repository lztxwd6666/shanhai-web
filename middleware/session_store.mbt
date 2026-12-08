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
    let id = cookie_value(req.header("cookie").unwrap_or(""), config.cookie)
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
    // Reuse the client's id, or mint one and set the cookie.
    let minted = id is None
    let sid = match id {
      Some(sid) => sid
      None =>
        match @util.random_token(32) {
          Some(fresh) => fresh
          None => return response
        }
    }
    cache.set(sid, @utf8.encode(value), ttl_s=config.ttl_s) catch {
      _ => return response
    }
    if minted {
      response.set_cookie(
        @http.Cookie::{
          name: config.cookie,
          value: sid,
          path: Some("/"),
          domain: None,
          expires: None,
          max_age: Some(config.ttl_s),
          secure: config.secure,
          http_only: true,
          same_site: Some("Lax"),
        }.to_set_cookie(),
      )
    } else {
      response
    }
  })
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
  @cache.Cache::set(cache, "sid-1", b"user=ada", ttl_s=60L) catch {
    _ => fail("seed")
  }
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.sid=sid-1")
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
