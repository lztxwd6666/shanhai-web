///|
/// A real loopback socket and the public Redis entry points. Synchronize on a
/// complete request, never on an assumed task scheduling order.
async fn with_listener(
  exercise : async (@socket.TcpServer, UInt16) -> Unit,
) -> Unit {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  @async.with_timeout(5_000, async fn() {
    exercise(server, server.local_addr().port)
  })
}

///|
async fn expect_select(peer : @socket.Tcp) -> Unit {
  let expected = b"*2\r\n$6\r\nSELECT\r\n$1\r\n2\r\n"
  assert_eq(peer.read_exactly(expected.length()), expected)
}

///|
async fn expect_ping(peer : @socket.Tcp) -> Unit {
  let expected = b"*1\r\n$4\r\nPING\r\n"
  assert_eq(peer.read_exactly(expected.length()), expected)
}

///|
async test "the last pool slot is reserved before SELECT completes" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, db=2, max_size=1)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => pool.acquire())
      let peer = server.accept()
      defer peer.close()
      expect_select(peer)
      let exhausted = @async.with_timeout_opt(500, async fn() {
        let _ = pool.acquire() catch {
          PoolError::Exhausted => return true
          _ => return false
        }
        false
      })
      assert_eq(exhausted, Some(true))
      peer.write(b"+OK\r\n")
      let first = pending.wait()
      pool.release(first)
      let second = pool.acquire()
      assert_true(physical_equal(first, second))
      pool.release(second)
    })
  })
}

///|
async test "close is terminal even for a connection still opening" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, db=2, max_size=1)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let _ = pool.acquire() catch {
          PoolError::Open(RedisError::Io(_)) => return true
          _ => return false
        }
        false
      })
      let peer = server.accept()
      defer peer.close()
      expect_select(peer)
      pool.close()
      peer.write(b"+OK\r\n")
      assert_true(pending.wait())
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live, 0)
    assert_eq(pool.idle.length(), 0)
  })
}

///|
async test "a late return cannot reopen a closed pool" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, max_size=1)
    let conn = pool.acquire()
    let peer = server.accept()
    defer peer.close()
    pool.close()
    pool.close()
    pool.release(conn)
    assert_true(conn.closed)
    assert_eq(pool.live, 0)
    assert_eq(pool.idle.length(), 0)
    let closed = try {
      ignore(pool.acquire())
      false
    } catch {
      PoolError::Open(RedisError::Io(_)) => true
      _ => false
    }
    assert_true(closed)
  })
}

///|
async test "duplicate and foreign returns cannot mint another borrower" {
  with_listener(async fn(server, port) {
    let first = Pool::new(port~, max_size=2)
    let other = Pool::new(port~, max_size=2)
    defer first.close()
    defer other.close()
    let conn = first.acquire()
    let peer = server.accept()
    defer peer.close()
    other.release(conn)
    assert_eq(other.idle.length(), 0)
    first.release(conn)
    first.release(conn)
    assert_eq(first.idle.length(), 1)
    assert_eq(first.live, 1)
    let next = first.acquire()
    assert_true(physical_equal(conn, next))
    next.close()
    first.release(next)
    assert_eq(first.live, 0)
  })
}

///|
async test "pool.run propagates operation errors and makes room for a new borrow" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, max_size=1)
    defer pool.close()
    let failed = try {
      pool.run(_ => raise RedisError::Server("operation failed"))
      false
    } catch {
      PoolError::Open(RedisError::Server(message)) =>
        message == "operation failed"
      _ => false
    }
    assert_true(failed)
    let peer = server.accept()
    defer peer.close()
    assert_eq(peer.read(), None)
    assert_eq(pool.live, 0)
    pool.run(_ => ())
    assert_eq(pool.idle.length(), 1)
  })
}

///|
async test "cancelling SELECT releases the socket and pending pool slot" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, db=2, max_size=1)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => pool.acquire())
      let peer = server.accept()
      defer peer.close()
      expect_select(peer)
      pending.cancel()
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live, 0)
    assert_eq(pool.idle.length(), 0)
  })
}

///|
async test "an interrupted pooled command never returns its socket to idle" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, max_size=1)
    defer pool.close()
    @async.with_task_group(group => {
      let work = group.spawn(() => pool.run(conn => ignore(ping(conn))))
      let peer = server.accept()
      defer peer.close()
      expect_ping(peer)
      work.cancel()
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live, 0)
    assert_eq(pool.idle.length(), 0)
  })
}

///|
async test "nonpositive Redis timeouts are configuration errors" {
  for timeout_ms in [0, -1] {
    let rejected = try {
      ignore(Conn::connect(timeout_ms~))
      false
    } catch {
      RedisError::Connect(message) => message == "timeout_ms must be positive"
      _ => false
    }
    assert_true(rejected)
    let pool = Pool::new(timeout_ms~)
    defer pool.close()
    let failed = try {
      ignore(pool.acquire())
      false
    } catch {
      PoolError::Open(RedisError::Connect(_)) => true
      _ => false
    }
    assert_true(failed)
    assert_eq(pool.live, 0)
  }
}

///|
async test "pool deadline covers the whole handshake and releases its reservation" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, db=2, max_size=1, timeout_ms=250)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let _ = pool.acquire() catch {
          PoolError::Open(RedisError::Connect(message)) =>
            return message == "connection timed out"
          _ => return false
        }
        false
      })
      let peer = server.accept()
      defer peer.close()
      expect_select(peer)
      assert_true(pending.wait())
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live, 0)
    assert_eq(pool.idle.length(), 0)
  })
}

///|
async test "a command timeout retires the socket before returning to the pool" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, max_size=1, timeout_ms=250)
    defer pool.close()
    let conn = pool.acquire()
    let peer = server.accept()
    defer peer.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let _ = ping(conn) catch {
          RedisError::Io(message) => return message == "command timed out"
          _ => return false
        }
        false
      })
      expect_ping(peer)
      assert_true(pending.wait())
    })
    assert_true(conn.closed)
    pool.release(conn)
    assert_eq(peer.read(), None)
    assert_eq(pool.live, 0)
    assert_eq(pool.idle.length(), 0)
    let replacement = pool.acquire()
    assert_false(physical_equal(replacement, conn))
    pool.release(replacement)
  })
}

///|
async test "a second call cannot consume the first call's reply" {
  with_listener(async fn(server, port) {
    let conn = Conn::connect(port~)
    defer conn.close()
    let peer = server.accept()
    defer peer.close()
    @async.with_task_group(group => {
      let first = group.spawn(() => ping(conn))
      expect_ping(peer)
      let busy = try {
        ignore(ping(conn))
        false
      } catch {
        RedisError::Io(_) => true
        _ => false
      }
      assert_true(busy)
      peer.write(b"+PONG\r\n")
      assert_true(first.wait())
    })
    assert_false(conn.closed)
  })
}

///|
async test "a Redis error is a complete reply so a direct connection can continue" {
  with_listener(async fn(server, port) {
    let conn = Conn::connect(port~)
    defer conn.close()
    let peer = server.accept()
    defer peer.close()
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        expect_ping(peer)
        peer.write(b"-ERR busy\r\n")
        expect_ping(peer)
        peer.write(b"+PONG\r\n")
      })
      let failed = try {
        ignore(ping(conn))
        false
      } catch {
        RedisError::Server(message) => message == "ERR busy"
        _ => false
      }
      assert_true(failed)
      assert_true(ping(conn))
    })
  })
}

///|
async test "a rejected SELECT leaves neither a socket nor a reservation" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, db=2, max_size=1)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let _ = pool.acquire() catch {
          PoolError::Open(RedisError::Server(_)) => return true
          _ => return false
        }
        false
      })
      let peer = server.accept()
      defer peer.close()
      expect_select(peer)
      peer.write(b"-ERR unknown database\r\n")
      assert_true(pending.wait())
      assert_eq(peer.read(), None)
    })
    assert_eq(pool.live, 0)
  })
}

///|
async test "a socket closed while idle is replaced within the cap" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, max_size=1)
    defer pool.close()
    let first = pool.acquire()
    let peer = server.accept()
    defer peer.close()
    pool.release(first)
    first.close()
    let replacement = pool.acquire()
    assert_false(physical_equal(first, replacement))
    assert_eq(pool.live, 1)
    pool.release(replacement)
    assert_eq(pool.idle.length(), 1)
  })
}
