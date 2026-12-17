///|
async test "pooled report snapshots return the only lease after commit or application error" {
  guard local_pg() is Some(probe) else { return }
  probe.close()
  let pool = Pool::new(
    host=pg_env("SHANHAI_PG_HOST", "127.0.0.1"),
    port=pg_port(),
    user=pg_env("SHANHAI_PG_USER", "vben"),
    password=pg_env("SHANHAI_PG_PASSWORD", ""),
    database=pg_env("SHANHAI_PG_DATABASE", "vben_backend"),
    max_size=1,
  )
  defer pool.close()
  let pid = pool.read_snapshot(async fn(conn) {
    assert_eq(conn.query("SHOW transaction_read_only"), [[Some("on")]])
    assert_eq(conn.query("SHOW transaction_isolation"), [
      [Some("repeatable read")],
    ])
    conn.query("SELECT pg_backend_pid()")
  })
  assert_eq(pool.idle_count(), 1)
  let failed = try {
    pool.read_snapshot(async fn(conn) {
      assert_eq(conn.query("SELECT pg_backend_pid()"), pid)
      raise Failure("report declined")
    })
    false
  } catch {
    Failure("report declined") => true
    e => raise e
  }
  assert_true(failed)
  assert_eq(pool.idle_count(), 1)
  pool.run(async fn(conn) {
    assert_eq(conn.query("SELECT pg_backend_pid()"), pid)
    assert_eq(conn.query("SHOW transaction_read_only"), [[Some("off")]])
  })
}
