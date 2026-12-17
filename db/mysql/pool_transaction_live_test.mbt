///|
test "MariaDB pool transaction ends before returning its only loan" {
  guard fixture_pool() is Some(pool) else { return }
  defer pool.close()
  let state = "SELECT @@in_transaction"
  assert_eq(pool.transaction(c => c.query(state, [])), [[Some("1")]])
  assert_eq(pool.run(c => c.query(state, [])), [[Some("0")]])
  let rejected = try {
    pool.transaction(c => {
      assert_eq(c.query(state, []), [[Some("1")]])
      raise Failure("cancel transaction")
    })
    false
  } catch {
    Failure("cancel transaction") => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(pool.run(c => c.query(state, [])), [[Some("0")]])
}
