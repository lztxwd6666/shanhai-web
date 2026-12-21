///|
/// `revoke_session` deletes a server-side session record, so the id stops
/// resolving on the next request. An id of the wrong shape is ignored rather
/// than used as a cache key, so a caller cannot delete an unrelated entry.

///|
fn revoke_request(cookie : String) -> @web.Request {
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
fn revoke_seen_service() -> @web.Service {
  @web.Service::new("seen", r => {
    @web.Response::text(r.extensions().get(SESSION_KEY).unwrap_or("missing"))
  })
}

///|
async test "revoke_session makes the id stop resolving" {
  let cache = @cache.Lru::new(capacity=8)
  let sid = "0123456789abcdef0123456789abcdef"
  @cache.Cache::set(cache, "shanhai:sid:" + sid, b"user=ada", ttl_s=60L) catch {
    _ => fail("seed")
  }
  revoke_session(cache, sid)
  // The record is gone from the store.
  assert_eq(@cache.Cache::get(cache, "shanhai:sid:" + sid), None)
  // And the next request carrying the revoked cookie loads no payload.
  let layer = session_store(cache)
  let res = (layer.func)(
    revoke_request("shanhai.store=" + sid),
    revoke_seen_service(),
  )
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "missing")
}

///|
async test "revoke_session ignores a malformed id" {
  let cache = @cache.Lru::new(capacity=8)
  // A short id, a 32-character id with an illegal character, and an id past
  // the 128-character upper bound. None may address the store, so a revoke
  // leaves each seeded entry untouched.
  let malformed = ["short", "0123456789abcdef0123456789abc:ef", "a".repeat(129)]
  for sid in malformed {
    @cache.Cache::set(cache, "shanhai:sid:" + sid, b"user=attacker", ttl_s=60L) catch {
      _ => fail("seed")
    }
  }
  for sid in malformed {
    revoke_session(cache, sid)
  }
  for sid in malformed {
    assert_eq(
      @cache.Cache::get(cache, "shanhai:sid:" + sid),
      Some(b"user=attacker"),
    )
  }
}

///|
async test "revoke_session is safe twice" {
  let cache = @cache.Lru::new(capacity=8)
  let sid = "0123456789abcdef0123456789abcdef"
  @cache.Cache::set(cache, "shanhai:sid:" + sid, b"user=ada", ttl_s=60L) catch {
    _ => fail("seed")
  }
  revoke_session(cache, sid)
  // The second call is a no-op, not an error.
  revoke_session(cache, sid)
  assert_eq(@cache.Cache::get(cache, "shanhai:sid:" + sid), None)
}
