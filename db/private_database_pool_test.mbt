///|
test "SQLite private database pools retain one native database across loans" {
  for path in [":memory:", ""] {
    let pool = Pool::new(path~, max_size=2)
    defer pool.close()
    pool.run(first => {
      first.exec("CREATE TABLE notes (id INTEGER PRIMARY KEY)")
      first.exec("INSERT INTO notes VALUES (7)")
      let exhausted = try {
        pool.run(_ => ())
        false
      } catch {
        PoolError::Exhausted => true
        error => raise error
      }
      assert_true(exhausted, msg=path)
      assert_eq((pool.live_count(), pool.idle_count()), (1, 0))
    })
    pool.run(next => {
      let stmt = next.prepare("SELECT id FROM notes")
      defer stmt.finalize()
      assert_eq(stmt.first([]).unwrap().at(0), Some(Integer(7L)))
    })
    assert_eq((pool.live_count(), pool.idle_count()), (1, 1))
  }
}
