///|
test "SQLite typed find refuses an ambiguous key in a customer view" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TEMP TABLE contact_channels (account_id text, channel text); " +
    "CREATE TEMP VIEW customer_contact AS SELECT account_id, channel FROM contact_channels",
  )
  let insert = conn.prepare("INSERT INTO contact_channels VALUES (?, ?)")
  defer insert.finalize()
  for
    (account, channel) in [
      ("O'Brien", "email"),
      ("O'Brien", "sms"),
      ("solo", "chat"),
    ] {
    insert.execute([Text(account), Text(channel)])
  }
  let mut decoded = 0
  let contacts = Table::new(
    name="temp.customer_contact",
    id_column="account_id",
    columns=["channel"],
    decode=row => {
      decoded = decoded + 1
      row_text(row, "channel")
    },
  )
  assert_eq(contacts.find(conn, Text("missing")), None)
  assert_eq(contacts.find(conn, Text("solo")), Some("chat"))

  let outcome = contacts.find(conn, Text("O'Brien")).unwrap_or("none") catch {
      DbError::Invalid(message) if message.contains("multiple rows") =>
        "ambiguous"
      e => raise e
    }
  assert_eq((outcome, decoded), ("ambiguous", 1))
  assert_eq(contacts.count_where(conn, [Eq("account_id", Text("O'Brien"))]), 2L)
}
