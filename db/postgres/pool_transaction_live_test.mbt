///|
async test "PostgreSQL pool transaction commits or rolls back before returning its only loan" {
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
  pool.run(async fn(c) {
    ignore(c.execute("CREATE TEMP TABLE pool_tx (id INTEGER PRIMARY KEY)"))
  })
  assert_eq(
    pool.transaction(async fn(c) {
      ignore(c.execute_params("INSERT INTO pool_tx VALUES ($1)", [Int(1L)]))
      42
    }),
    42,
  )
  let rejected = try {
    pool.transaction(async fn(c) {
      ignore(c.execute_params("INSERT INTO pool_tx VALUES ($1)", [Int(2L)]))
      raise Failure("cancel write")
    })
    false
  } catch {
    Failure("cancel write") => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(pool.idle_count(), 1)
  assert_eq(pool.run(async fn(c) { c.query("SELECT id FROM pool_tx") }), [
    [Some("1")],
  ])
}
