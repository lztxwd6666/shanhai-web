///|
/// Server-side sessions must not adopt a client-supplied id for a new session:
/// an attacker who can plant a cookie would otherwise fix the victim's session
/// to an id it knows (session fixation). A write rotates the id; an id that is
/// not the expected shape is ignored.

///|
fn store_req(cookie : String) -> @web.Request {
  let h = @http.Headers::new()
  h.add("Cookie", cookie)
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
}

///|
async test "a client-supplied id is rotated when the session is written" {
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  let planted = "attacker-chosen-id-0123456789abcdef"
  @cache.Cache::set(cache, "shanhai:sid:" + planted, b"old", ttl_s=60L) catch {
    _ => fail("seed")
  }
  let req = store_req("shanhai.store=" + planted)
  let next = @web.Service::new("ok", r => {
    r.extensions().set(SESSION_NEW_KEY, "user=ada")
    @web.Response::text("ok")
  })
  let res = (layer.func)(req, next)
  // A new id is issued, and the planted one is gone.
  assert_eq(res.cookies().length(), 1)
  let set_cookie = res.cookies()[0]
  assert_false(set_cookie.contains(planted), msg=set_cookie)
  assert_eq(@cache.Cache::get(cache, "shanhai:sid:" + planted), None)
}

///|
async test "an id of the wrong shape is ignored" {
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  @cache.Cache::set(cache, "short", b"user=attacker", ttl_s=60L) catch {
    _ => fail("seed")
  }
  let req = store_req("shanhai.store=short")
  let next = @web.Service::new("ok", r => {
    let seen = r.extensions().get(SESSION_KEY).unwrap_or("missing")
    @web.Response::text(seen)
  })
  let res = (layer.func)(req, next)
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "missing")
}

///|
async test "a well-formed returning id still loads its session" {
  // Rotation applies to writes; a read must still find the existing session.
  let cache = @cache.Lru::new(capacity=8)
  let layer = session_store(cache)
  let sid = "0123456789abcdef0123456789abcdef"
  // Session keys are namespaced so a client id cannot collide with app data.
  @cache.Cache::set(cache, "shanhai:sid:" + sid, b"user=ada", ttl_s=60L) catch {
    _ => fail("seed")
  }
  let req = store_req("shanhai.store=" + sid)
  let next = @web.Service::new("ok", r => {
    let seen = r.extensions().get(SESSION_KEY).unwrap_or("missing")
    @web.Response::text(seen)
  })
  let res = (layer.func)(req, next)
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "user=ada")
}
