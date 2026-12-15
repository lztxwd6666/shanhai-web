///|
/// Synchronize on actual loopback protocol messages rather than scheduler
/// timing. Delaying one valid startup reply keeps a loan in flight.
async fn with_pg_listener(
  exercise : async (@socket.TcpServer, UInt16) -> Unit,
) -> Unit {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  @async.with_timeout(5_000, async fn() {
    exercise(server, server.local_addr().port)
  })
}

///|
async fn expect_ssl_request(peer : @socket.Tcp) -> Unit {
  assert_eq(peer.read_exactly(8), b"\x00\x00\x00\x08\x04\xd2\x16\x2f")
}

///|
async fn complete_startup(peer : @socket.Tcp) -> Unit {
  peer.write(b"N")
  let startup = encode_startup([
    ("user", "app"),
    ("database", "app"),
    ("client_encoding", "UTF8"),
    ("application_name", "shanhai"),
    ("options", "-c statement_timeout=30000"),
  ])
  assert_eq(peer.read_exactly(startup.length()), startup)
  peer.write(b"R\x00\x00\x00\x08\x00\x00\x00\x00Z\x00\x00\x00\x05I")
}

///|
fn single_pool(port : UInt16) -> Pool {
  Pool::new(port~, user="app", password="", database="app", max_size=1)
}

///|
async test "startup reserves a PostgreSQL slot and only the owner can take it back" {
  with_pg_listener(async fn(server, port) {
    let pool = single_pool(port)
    let other = single_pool(port)
    defer pool.close()
    defer other.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => pool.acquire())
      let peer = server.accept()
      defer peer.close()
      expect_ssl_request(peer)
      assert_eq(pool.live_count(), 1)
      let exhausted = try {
        ignore(pool.acquire())
        false
      } catch {
        PoolError::Exhausted => true
        _ => false
      }
      assert_true(exhausted)
      complete_startup(peer)
      let conn = pending.wait()
      other.release(conn)
      assert_eq(other.idle_count(), 0)
      pool.release(conn)
      pool.release(conn)
      assert_eq(pool.idle_count(), 1)
      let next = pool.acquire()
      assert_true(physical_equal(conn, next))
      pool.close()
      pool.close()
      assert_eq(pool.live_count(), 1)
      pool.release(next)
      pool.release(next)
      assert_eq(pool.live_count(), 0)
      assert_eq(peer.read(), None)
    })
  })
}

///|
async test "closing a PostgreSQL pool while connecting retires the finished loan" {
  with_pg_listener(async fn(server, port) {
    let pool = single_pool(port)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let _ = pool.acquire() catch {
          PoolError::Closed => return true
          _ => return false
        }
        false
      })
      let peer = server.accept()
      defer peer.close()
      expect_ssl_request(peer)
      pool.close()
      complete_startup(peer)
      assert_true(pending.wait())
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live_count(), 0)
    assert_eq(pool.idle_count(), 0)
  })
}

///|
async test "cancelled startup releases the PostgreSQL socket and reserved slot" {
  with_pg_listener(async fn(server, port) {
    let pool = single_pool(port)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => pool.acquire())
      let peer = server.accept()
      defer peer.close()
      expect_ssl_request(peer)
      pending.cancel()
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live_count(), 0)
    assert_eq(pool.idle_count(), 0)
  })
}

///|
async test "pool forwards mandatory TLS and closes on refusal" {
  with_pg_listener(async fn(server, port) {
    let pool = Pool::new(
      port~,
      user="app",
      password="",
      database="app",
      ssl_mode=Require,
    )
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let _ = pool.acquire() catch {
          PoolError::Open(PgError::Io(message)) =>
            return message == "server refused TLS"
          _ => return false
        }
        false
      })
      let peer = server.accept()
      defer peer.close()
      expect_ssl_request(peer)
      peer.write(b"N")
      assert_true(pending.wait())
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live_count(), 0)
  })
}

///|
async test "connect deadline includes waiting for the PostgreSQL startup reply" {
  with_pg_listener(async fn(server, port) {
    let pool = Pool::new(
      port~,
      user="app",
      password="",
      database="app",
      connect_timeout_ms=350,
    )
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let _ = pool.acquire() catch {
          PoolError::Open(PgError::Io(message)) =>
            return message == "connection timed out"
          _ => return false
        }
        false
      })
      let peer = server.accept()
      defer peer.close()
      expect_ssl_request(peer)
      assert_true(pending.wait())
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live_count(), 0)
  })
}
