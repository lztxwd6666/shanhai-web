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

///|
/// A cache value is bytes, not text. The Redis backend used to store
/// `decode_lossy(value)`, so every non-UTF-8 byte came back as U+FFFD while the
/// LRU backend kept the bytes — the same trait, two behaviours.
async test "redis cache round-trips arbitrary bytes" {
  let conn = match local_redis() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let c = RedisCache::new(conn, prefix="shanhai-test-bin")
  // A NUL, a lone 0xFF (invalid UTF-8), and a backslash: bytes a text
  // round-trip would damage.
  let payload : Bytes = b"\x00\xff\\\x01\xfe"
  Cache::set(c, "bin", payload, ttl_s=60L) catch {
    _ => fail("set")
  }
  let got = Cache::get(c, "bin") catch { _ => fail("get") }
  assert_eq(got, Some(payload))
  Cache::delete(c, "bin") catch {
    _ => fail("delete")
  }
}
