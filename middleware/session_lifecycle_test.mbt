///|
/// The lifecycle a store session supports today: a handler can revoke the
/// session a request was loaded under, clear the cookie, and the combination
/// is exactly the logout recipe. A writing request rotates the id it exposed.

///|
fn lifecycle_request(cookie : String) -> @web.Request {
  let headers = @http.Headers::new()
  if cookie.length() > 0 {
    headers.add("Cookie", cookie)
  }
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
/// The id a `Set-Cookie` value assigns.
fn issued_id(set_cookie : String) -> String {
  let pair = set_cookie.split(";").next().unwrap_or("")
  match pair.find("=") {
    Some(i) => pair[i + 1:].to_owned()
    None => ""
  }
}

///|
/// A cookie that tells the browser to drop the session cookie, as a logout
/// handler sends it. The name and `Secure` attribute are public config.
fn clearing_cookie(config : SessionStoreConfig) -> String {
  @http.Cookie::{
    name: config.cookie,
    value: "",
    path: Some("/"),
    domain: None,
    expires: None,
    max_age: Some(0L),
    secure: config.secure,
    http_only: true,
    same_site: Some("Lax"),
  }.to_set_cookie()
}

///|
fn lifecycle_body(res : @web.Response) -> String {
  @utf8.decode_lossy(res.inner().body().bytes_of())
}

///|
async test "logout revokes and clears" {
  let cache = @cache.Lru::new(capacity=8)
  let config = SessionStoreConfig::default()
  let sid = "0123456789abcdef0123456789abcdef"
  @cache.Cache::set(cache, "shanhai:sid:" + sid, b"user=ada", ttl_s=60L) catch {
    _ => fail("seed")
  }
  let layer = session_store(cache, config~)
  // The logout handler: revoke what this request loaded, then tell the
  // browser to forget the cookie.
  let logout = @web.Service::new("logout", r => {
    match r.extensions().get(SESSION_ID_KEY) {
      Some(loaded) => revoke_session(cache, loaded)
      None => ()
    }
    @web.Response::text("bye").set_cookie(clearing_cookie(config))
  })
  let res = (layer.func)(lifecycle_request("shanhai.store=" + sid), logout)
  // Exactly one clearing cookie, carrying `Max-Age=0`.
  assert_eq(res.cookies().length(), 1)
  assert_true(res.cookies()[0].contains("Max-Age=0"), msg=res.cookies()[0])
  // The record is gone, and the cookie no longer resolves.
  assert_eq(@cache.Cache::get(cache, "shanhai:sid:" + sid), None)
  let probe = @web.Service::new("probe", r => {
    @web.Response::text(r.extensions().get(SESSION_KEY).unwrap_or("missing"))
  })
  let again = (layer.func)(lifecycle_request("shanhai.store=" + sid), probe)
  assert_eq(lifecycle_body(again), "missing")
}

///|
async test "a logout that also writes leaves a live cookie" {
  let cache = @cache.Lru::new(capacity=8)
  let config = SessionStoreConfig::default()
  let sid = "0123456789abcdef0123456789abcdef"
  @cache.Cache::set(cache, "shanhai:sid:" + sid, b"user=ada", ttl_s=60L) catch {
    _ => fail("seed")
  }
  let layer = session_store(cache, config~)
  // A handler that clears the cookie and writes a new session in one
  // response. The middleware appends its own live cookie after the handler's,
  // which is why a logout must not also write: the browser would keep the
  // live one.
  let handler = @web.Service::new("both", r => {
    r.extensions().set(SESSION_NEW_KEY, "user=bob")
    @web.Response::text("ok").set_cookie(clearing_cookie(config))
  })
  let res = (layer.func)(lifecycle_request("shanhai.store=" + sid), handler)
  assert_eq(res.cookies().length(), 2)
  // The handler's clearing cookie comes first, the middleware's live one last.
  assert_true(res.cookies()[0].contains("Max-Age=0"), msg=res.cookies()[0])
  assert_false(res.cookies()[1].contains("Max-Age=0"), msg=res.cookies()[1])
}

///|
async test "a writing request rotates the id it exposed" {
  let cache = @cache.Lru::new(capacity=8)
  let presented = "0123456789abcdef0123456789abcdef"
  @cache.Cache::set(
    cache,
    "shanhai:sid:" + presented,
    b"user=ada:counter=0",
    ttl_s=60L,
  ) catch {
    _ => fail("seed")
  }
  let layer = session_store(cache)
  // The handler reports the id it saw and writes a new session.
  let handler = @web.Service::new("write", r => {
    let seen = r.extensions().get(SESSION_ID_KEY).unwrap_or("none")
    r.extensions().set(SESSION_NEW_KEY, "user=ada:counter=1")
    @web.Response::text(seen)
  })
  let res = (layer.func)(
    lifecycle_request("shanhai.store=" + presented),
    handler,
  )
  // The handler saw the presented id.
  assert_eq(lifecycle_body(res), presented)
  // The response issues a different id, and the records moved with it.
  assert_eq(res.cookies().length(), 1)
  let fresh = issued_id(res.cookies()[0])
  assert_true(fresh != presented, msg=fresh)
  assert_eq(@cache.Cache::get(cache, "shanhai:sid:" + presented), None)
  assert_eq(
    @cache.Cache::get(cache, "shanhai:sid:" + fresh),
    Some(b"user=ada:counter=1"),
  )
  // A returning client carrying the issued id resolves the session the
  // middleware itself minted — the round trip a real browser would make.
  let probe = @web.Service::new("probe", r => {
    @web.Response::text(r.extensions().get(SESSION_KEY).unwrap_or("missing"))
  })
  let reload = (layer.func)(lifecycle_request("shanhai.store=" + fresh), probe)
  assert_eq(lifecycle_body(reload), "user=ada:counter=1")
}
