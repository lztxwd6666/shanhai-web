///|
/// Wait for the full request on a real socket before cancelling the borrower.
/// A partially read stream must never be lent to a second callback.
async test "cancelling a PostgreSQL query retires the pooled stream" {
  with_pg_listener(async fn(server, port) {
    let pool = single_pool(port)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        pool.run(c => ignore(c.query("SELECT 42")))
      })
      let peer = server.accept()
      defer peer.close()
      expect_ssl_request(peer)
      complete_startup(peer)
      let expected = b"Q\x00\x00\x00\x0eSELECT 42\x00"
      assert_eq(peer.read_exactly(expected.length()), expected)
      pending.cancel()
    })
    assert_eq(pool.live_count(), 0)
    assert_eq(pool.idle_count(), 0)
  })
}

///|
async test "a PostgreSQL stream closed during a query never returns to idle" {
  with_pg_listener(async fn(server, port) {
    let pool = single_pool(port)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let _ = pool.run(c => c.query_rows("SELECT $1::int", [Int(42L)])) catch {
          PgError::Io(_) => return true
          _ => return false
        }
        false
      })
      let peer = server.accept()
      expect_ssl_request(peer)
      complete_startup(peer)
      let expected = @buffer.Buffer()
      encode_parse(expected, "", "SELECT $1::int", [])
      encode_bind(expected, "", "", [Int(42L)])
      encode_describe(expected, b'S', "")
      encode_execute(expected, "", 0)
      encode_sync(expected)
      assert_eq(peer.read_exactly(expected.length()), expected.to_bytes())
      peer.close()
      assert_true(pending.wait())
    })
    assert_eq(pool.live_count(), 0)
    assert_eq(pool.idle_count(), 0)
  })
}

///|
async test "overlapping PostgreSQL operations cannot take each other's replies" {
  with_pg_listener(async fn(server, port) {
    let pool = single_pool(port)
    defer pool.close()
    @async.with_task_group(group => {
      let loan = group.spawn(() => pool.acquire())
      let peer = server.accept()
      defer peer.close()
      expect_ssl_request(peer)
      complete_startup(peer)
      let conn = loan.wait()
      let first = group.spawn(() => conn.execute("UPDATE notes SET n = 1"))
      let expected = b"Q\x00\x00\x00\x1bUPDATE notes SET n = 1\x00"
      assert_eq(peer.read_exactly(expected.length()), expected)
      let rejected = try {
        ignore(conn.query_params("SELECT $1::int", [Int(1L)]))
        false
      } catch {
        PgError::Invalid(_) => true
        _ => false
      }
      assert_true(rejected)
      peer.write(b"C\x00\x00\x00\x0dUPDATE 1\x00Z\x00\x00\x00\x05I")
      assert_eq(first.wait(), 1)
      pool.release(conn)
      assert_eq(pool.idle_count(), 1)
    })
  })
}
