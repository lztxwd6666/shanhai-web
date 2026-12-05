///|
/// The Redis backend, verified against a local server; skipped when absent.
async fn local_redis() -> @redis.Conn? {
  Some(@redis.Conn::connect()) catch {
    _ => None
  }
}

///|
async test "redis cache round trip" {
  let conn = match local_redis() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let c = RedisCache::new(conn, prefix="shanhai-test")
  Cache::set(c, "k", b"v", ttl_s=60L) catch {
    _ => fail("set")
  }
  assert_eq(Cache::get(c, "k") catch { _ => fail("get") }, Some(b"v"))
  Cache::delete(c, "k") catch {
    _ => fail("delete")
  }
  assert_eq(Cache::get(c, "k") catch { _ => fail("get2") }, None)
}

///|
async test "get_or_load populates the redis cache" {
  let conn = match local_redis() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let c = RedisCache::new(conn, prefix="shanhai-test2")
  Cache::delete(c, "load") catch {
    _ => ()
  }
  let calls = @ref.Ref(0)
  let load = async fn() {
    @async.pause()
    calls.val = calls.val + 1
    b"loaded"
  }
  let first = get_or_load(c, "load", ttl_s=60L, load) catch { _ => fail("l1") }
  let second = get_or_load(c, "load", ttl_s=60L, load) catch { _ => fail("l2") }
  assert_eq(first, b"loaded")
  assert_eq(second, b"loaded")
  assert_eq(calls.val, 1)
  Cache::delete(c, "load") catch {
    _ => ()
  }
}
