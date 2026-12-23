///|
fn pair_fixture() -> @db.Int64PairTable[String] raise @db.DbError {
  @db.Int64PairTable::new(
    name="lines",
    first_key="order_id",
    second_key="line_no",
    columns=["order_id", "line_no", "body", "memo"],
    decode=row => @db.row_text(row, "memo"),
  )
}

///|
test "pair writable subset rejects duplicates, unknown names and both keys" {
  let table = pair_fixture()
  for targets in [["body", "body"], ["missing"], ["order_id"], ["line_no"]] {
    let outcome = Ok(table.with_writable_columns(targets)) catch { e => Err(e) }
    assert_true(outcome is Err(@db.DbError::Invalid(_)))
  }
}

///|
test "pair writable subset narrows without mutating descriptor or projection" {
  let conn = @db.Conn::open(path=":memory:")
  defer conn.close()
  conn.exec(
    "CREATE TABLE lines(order_id INT, line_no INT, body TEXT, memo TEXT DEFAULT 'draft', PRIMARY KEY(order_id, line_no)) STRICT, WITHOUT ROWID",
  )
  let original = pair_fixture()
  let targets = ["body"]
  let narrow = original.with_writable_columns(targets)
  targets[0] = "memo"
  assert_eq(narrow.insert(conn, (7L, 1L), [("body", @db.Text("first"))]), 1L)
  assert_eq(narrow.find(conn, (7L, 1L)), Some("draft"))
  let update = [("memo", @db.Text("reviewed"))]
  let refused = Ok(narrow.update(conn, (7L, 1L), update)) catch { e => Err(e) }
  assert_true(refused is Err(@db.DbError::Invalid(_)))
  assert_eq(original.update(conn, (7L, 1L), update), 1L)
  assert_eq(narrow.find(conn, (7L, 1L)), Some("reviewed"))
}
