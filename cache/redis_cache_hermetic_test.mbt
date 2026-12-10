///|
/// Byte-exact tests for the Redis backend against an in-process RESP server.
///
/// Each test binds a listener on `127.0.0.1:0` (the kernel assigns a free
/// port), reads one complete request, records the exact bytes that arrived,
/// and answers with a canned reply. The cache is driven only through the
/// public `Cache` methods over a real `@redis.Conn`, so the assertions pin
/// what goes on the wire rather than what a private encoder claims it builds.

///|
/// Read one complete RESP request, or `None` when the peer goes away first.
async fn read_one_request(peer : @socket.Tcp) -> Bytes? {
  let buffer = @buffer.Buffer()
  for ;; {
    let decoded = @redis.decode(buffer.to_bytes()) catch { _ => return None }
    match decoded {
      @redis.Decoded::Reply(_, used) =>
        return Some(buffer.to_bytes()[:used].to_owned())
      @redis.Decoded::Incomplete => {
        let chunk = peer.read() catch { _ => return None }
        match chunk {
          None => return None
          Some(data) => buffer.write_bytesview(data)
        }
      }
    }
  }
}

///|
/// Record one request and answer it with `reply`.
async fn serve_one(
  peer : @socket.Tcp,
  reply : Bytes,
  captured : @ref.Ref[Bytes?],
) -> Unit {
  match read_one_request(peer) {
    None => ()
    Some(request) => {
      captured.val = Some(request)
      peer.write(reply) catch {
        _ => ()
      }
    }
  }
}

///|
/// Run `client` against an in-process Redis that answers its one request with
/// `reply`, recording the request bytes into `captured`.
async fn with_scripted_redis(
  reply : Bytes,
  captured : @ref.Ref[Bytes?],
  client : async (@redis.Conn) -> Unit,
) -> Unit {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0")) catch {
    _ => fail("cannot bind an in-process RESP server")
  }
  defer server.close()
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      let peer = server.accept() catch { _ => return }
      defer peer.close()
      serve_one(peer, reply, captured)
    })
    let conn = @redis.Conn::connect(port=server.local_addr().port) catch {
      _ => fail("cannot connect to the in-process RESP server")
    }
    defer conn.close()
    client(conn)
  })
}

///|
async test "redis cache set is byte exact" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b"+OK\r\n", captured, async fn(conn) {
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    Cache::set(cache, "k", b"\xff\x00abc", ttl_s=60L) catch {
      _ => fail("set raised")
    }
  })
  assert_eq(
    captured.val,
    Some(
      b"*5\r\n$3\r\nSET\r\n$17\r\nshanhai-test:v1:k\r\n$5\r\n\xff\x00abc\r\n$2\r\nEX\r\n$2\r\n60\r\n",
    ),
  )
}

///|
async test "redis cache get returns the stored bytes" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b"$5\r\n\xff\x00abc\r\n", captured, async fn(conn) {
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    let value = Cache::get(cache, "k") catch { _ => fail("get raised") }
    assert_eq(value, Some(b"\xff\x00abc"))
  })
  assert_eq(
    captured.val,
    Some(b"*2\r\n$3\r\nGET\r\n$17\r\nshanhai-test:v1:k\r\n"),
  )
}

///|
async test "a zero ttl sets no expiry" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b"+OK\r\n", captured, async fn(conn) {
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    Cache::set(cache, "k0", b"\xfe\x00", ttl_s=0L) catch {
      _ => fail("set raised")
    }
  })
  assert_eq(
    captured.val,
    Some(b"*3\r\n$3\r\nSET\r\n$18\r\nshanhai-test:v1:k0\r\n$2\r\n\xfe\x00\r\n"),
  )
}

///|
async test "a miss reads as none" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b"$-1\r\n", captured, async fn(conn) {
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    assert_eq(Cache::get(cache, "k") catch { _ => fail("get raised") }, None)
  })
}

///|
async test "a reply that is not a value reads as none" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b"+OK\r\n", captured, async fn(conn) {
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    assert_eq(Cache::get(cache, "k") catch { _ => fail("get raised") }, None)
  })
}

///|
async test "a failed write is not a silent success" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b"+OK\r\n", captured, async fn(conn) {
    conn.close()
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    let raised = try {
      Cache::set(cache, "k", b"v", ttl_s=0L)
      false
    } catch {
      _ => true
    }
    assert_true(raised)
  })
}

///|
async test "a failed read reads as a miss" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b"+OK\r\n", captured, async fn(conn) {
    conn.close()
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    assert_eq(Cache::get(cache, "k") catch { _ => fail("get raised") }, None)
  })
}

///|
async test "a failed delete does not raise" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b"+OK\r\n", captured, async fn(conn) {
    conn.close()
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    let raised = try {
      Cache::delete(cache, "k")
      false
    } catch {
      _ => true
    }
    assert_false(raised)
  })
}

///|
async test "delete addresses the prefixed key" {
  let captured : @ref.Ref[Bytes?] = @ref.Ref(None)
  with_scripted_redis(b":1\r\n", captured, async fn(conn) {
    let cache = RedisCache::new(conn, prefix="shanhai-test")
    Cache::delete(cache, "k")
  })
  assert_eq(
    captured.val,
    Some(b"*2\r\n$3\r\nDEL\r\n$17\r\nshanhai-test:v1:k\r\n"),
  )
}
