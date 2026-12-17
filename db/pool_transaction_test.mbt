///|
test "SQLite pool transaction commits or rolls back before returning its only loan" {
  let pool = Pool::new(path=":memory:", max_size=1)
  defer pool.close()
  pool.run(c => c.exec("CREATE TABLE items (id INTEGER PRIMARY KEY)"))
  assert_eq(
    pool.transaction(c => {
      let insert = c.prepare("INSERT INTO items VALUES (?)")
      defer insert.finalize()
      ignore(insert.execute([Integer(1L)]))
      42
    }),
    42,
  )
  let rejected = try {
    pool.transaction(c => {
      let insert = c.prepare("INSERT INTO items VALUES (?)")
      defer insert.finalize()
      ignore(insert.execute([Integer(2L)]))
      raise Failure("cancel write")
    })
    false
  } catch {
    Failure("cancel write") => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(pool.idle_count(), 1)
  assert_eq(pool.run(c => saved_ids(c)), [Some(Integer(1L))])
}
