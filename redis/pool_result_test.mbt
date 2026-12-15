///|
async test "pool.run still supports Unit calls and function references" {
  with_listener((_server, port) => {
    let pool = Pool::new(port~, max_size=1)
    defer pool.close()
    let typed : async (Pool, async (Conn) -> Unit raise RedisError) -> Unit raise PoolError = Pool::run
    let inferred = Pool::run
    let mut calls = 0
    pool.run(_ => calls += 1)
    typed(pool, _ => calls += 1)
    inferred(pool, _ => calls += 1)
    assert_eq(calls, 3)
  })
}

///|
async test "pool.run returns TTL results and releases the connection for reuse" {
  with_listener(async fn(server, port) {
    let pool = Pool::new(port~, max_size=1)
    defer pool.close()
    @async.with_task_group(group => {
      let pending = group.spawn(async fn() {
        let present : Int64 = pool.run(conn => ttl(conn, "page"))
        let absent : Int64 = pool.run(conn => ttl(conn, "missing"))
        (present, absent)
      })
      let peer = server.accept()
      defer peer.close()
      let present = b"*2\r\n$3\r\nTTL\r\n$4\r\npage\r\n"
      assert_eq(peer.read_exactly(present.length()), present)
      peer.write(b":42\r\n")
      let absent = b"*2\r\n$3\r\nTTL\r\n$7\r\nmissing\r\n"
      assert_eq(peer.read_exactly(absent.length()), absent)
      peer.write(b":-2\r\n")
      assert_eq(pending.wait(), (42L, -2L))
    })
  })
}
