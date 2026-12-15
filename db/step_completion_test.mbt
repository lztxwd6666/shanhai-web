///|
test "completed SQLite insert does not run again before reset" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE readings (value INTEGER)")
  let insert = conn.prepare("INSERT INTO readings VALUES (?)")
  defer insert.finalize()
  insert.bind([Integer(7L)])
  assert_eq(insert.step(), StepResult::Done)
  assert_eq(insert.step(), StepResult::Done)
  insert.reset()
  insert.bind([Integer(12L)])
  assert_eq(insert.step(), StepResult::Done)
  let select = conn.prepare("SELECT value FROM readings ORDER BY value")
  defer select.finalize()
  assert_eq(select.all([]).map(row => row.at(0)), [
    Some(Integer(7L)),
    Some(Integer(12L)),
  ])
}

///|
test "completed SQLite read stays done until explicit reset" {
  let conn = Conn::memory()
  defer conn.close()
  let stmt = conn.prepare("SELECT ? AS reading")
  defer stmt.finalize()
  stmt.bind([Integer(7L)])
  assert_eq(stmt.step(), StepResult::Row)
  assert_eq(stmt.column_value(0), Integer(7L))
  assert_eq(stmt.step(), StepResult::Done)
  assert_eq(stmt.step(), StepResult::Done)
  stmt.reset()
  stmt.bind([Integer(12L)])
  assert_eq(stmt.step(), StepResult::Row)
  assert_eq(stmt.column_value(0), Integer(12L))
  assert_eq(stmt.step(), StepResult::Done)
  assert_eq(stmt.first([Integer(15L)]).unwrap().at(0), Some(Integer(15L)))
  assert_eq(stmt.all([Integer(16L)])[0].at(0), Some(Integer(16L)))
}

///|
test "SQLite statement execute still resets after a normal constraint error" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE readings (value INTEGER UNIQUE)")
  let stmt = conn.prepare("INSERT INTO readings VALUES (?)")
  defer stmt.finalize()
  stmt.execute([Integer(7L)])
  let rejected = try {
    stmt.execute([Integer(7L)])
    false
  } catch {
    DbError::Step(message) => message.contains("UNIQUE")
    e => raise e
  }
  assert_true(rejected)
  stmt.execute([Integer(12L)])
  let read = conn.prepare("SELECT value FROM readings ORDER BY value")
  defer read.finalize()
  assert_eq(read.all([]).map(row => row.at(0)), [
    Some(Integer(7L)),
    Some(Integer(12L)),
  ])
}
