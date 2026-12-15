///|
fn bind_diagnostic(stmt : Statement, value : Value) -> String raise {
  try {
    stmt.bind([value])
    "unexpected success"
  } catch {
    DbError::Bind(message) => message
    e => raise e
  }
}

///|
test "SQLite binding a stepped statement reports its own error and allows reset" {
  let conn = Conn::memory()
  defer conn.close()
  let separate = Conn::memory()
  defer separate.close()
  let stmt = conn.prepare("SELECT ?")
  defer stmt.finalize()
  let values : Array[Value] = [
    Null,
    Integer(3L),
    Real(1.25),
    Text("new"),
    Blob(b"new"),
  ]
  for value in values {
    stmt.bind([Text("original")])
    assert_eq(stmt.step(), StepResult::Row)
    let original = bind_diagnostic(stmt, value)
    ignore(separate.prepare("SELECT absent_field FROM absent_table")) catch {
      DbError::Prepare(_) => ()
      e => raise e
    }
    let diagnostic = bind_diagnostic(stmt, value)
    assert_true(diagnostic.contains("misuse"), msg=diagnostic)
    assert_eq(diagnostic, original)
    stmt.reset()
    assert_eq(stmt.first([value]).unwrap().at(0), Some(value))
  }
}
