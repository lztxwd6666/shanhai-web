///|
test "SQLite typed insert returns a rowid for an all-default row" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE tickets (token TEXT NOT NULL PRIMARY KEY ON CONFLICT IGNORE DEFAULT 'new', state TEXT DEFAULT 'draft')",
  )
  let tickets : Table[Unit] = Table::new(
    name="tickets",
    id_column="token",
    columns=[],
    decode=_ => abort("insert returns rowid, not a decoded row"),
  )
  // The declared key is text. The regular insert path returns SQLite rowid.
  assert_eq(tickets.insert(conn, []), 1L)
  let rows = sqlite_join_rows(
    conn,
    Select::new("tickets").columns(["token", "state"]).to_sql(),
  )
  assert_eq(rows.map(row => (row_text(row, "token"), row_text(row, "state"))), [
    (Some("new"), Some("draft")),
  ])
  // Schema-level IGNORE still skips a conflicting DEFAULT row.
  let skipped = try {
    ignore(tickets.insert(conn, []))
    false
  } catch {
    DbError::Step("insert did not insert one row") => true
    e => raise e
  }
  assert_true(skipped)
  assert_eq(tickets.count(conn), 1L)

  let writable : Table[Unit] = Table::new(
    name="tickets",
    id_column="token",
    columns=["token", "state"],
    decode=_ => abort("insert does not call the decoder"),
  )
  assert_eq(
    writable.insert(conn, [("token", Text("manual")), ("state", Null)]),
    2L,
  )
  let explicit_null = sqlite_join_rows(
    conn,
    Select::new("tickets").where_eq("token", Text("manual")).to_sql(),
  )
  assert_eq(explicit_null[0].get("state"), Some(Null))
}
