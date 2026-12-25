///|
test "SQLite NaN bind fails before changing any previous bindings" {
  let conn = Conn::memory()
  defer conn.close()
  let stmt = conn.prepare("SELECT ?, ?")
  defer stmt.finalize()
  stmt.bind([Text("original"), Real(1.5)])
  let error = try {
    stmt.bind([Text("replacement"), Real(0.0 / 0.0)])
    ""
  } catch {
    DbError::Bind(message) => message
    other => raise other
  }
  assert_eq(error, "SQLite parameter 2 cannot be NaN; bind Null explicitly")
  assert_eq(stmt.step(), StepResult::Row)
  assert_eq(stmt.column_value(0), Text("original"))
  assert_eq(stmt.column_value(1), Real(1.5))
}

///|
test "SQLite bind keeps explicit NULL, finite and infinite REAL values" {
  let conn = Conn::memory()
  defer conn.close()
  let stmt = conn.prepare("SELECT ?")
  defer stmt.finalize()
  let values : Array[Value] = [
    Null,
    Real(1.5),
    Real(1.0 / 0.0),
    Real(-1.0 / 0.0),
  ]
  for value in values {
    assert_eq(stmt.first([value]).unwrap().at(0), Some(value))
  }
}
