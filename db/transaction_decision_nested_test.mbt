///|
test "SQLite explicit nested decisions preserve the active parent transaction" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE updates (note TEXT NOT NULL) STRICT")
  conn.transaction(conn => {
    conn.exec("INSERT INTO updates VALUES ('required')")
    let rejected = conn.transaction_decide(conn => {
      conn.exec("INSERT INTO updates VALUES ('optional')")
      @db.Rollback("declined")
    })
    assert_eq(rejected, "declined")
    let accepted = conn.transaction_decide(conn => {
      conn.exec("INSERT INTO updates VALUES ('follow-up')")
      @db.Commit("accepted")
    })
    assert_eq(accepted, "accepted")
  })
  let undone = conn.transaction_decide(conn => {
    conn.transaction_decide(conn => {
      conn.exec("INSERT INTO updates VALUES ('not yet durable')")
      @db.Commit(())
    })
    @db.Rollback("outer declined")
  })
  assert_eq(undone, "outer declined")
  let read = conn.prepare("SELECT note FROM updates ORDER BY rowid")
  defer read.finalize()
  assert_eq(read.all([]).map(row => @db.row_text(row, "note")), [
    Some("required"),
    Some("follow-up"),
  ])
}
