///|
async test "PostgreSQL typed find refuses an ambiguous key in a customer view" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE contact_channels (account_id text, channel text)",
    ),
  )
  ignore(
    conn.execute(
      "CREATE TEMP VIEW customer_contact AS SELECT account_id, channel FROM contact_channels",
    ),
  )
  for
    (account, channel) in [
      ("O'Brien", "email"),
      ("O'Brien", "sms"),
      ("solo", "chat"),
    ] {
    ignore(
      conn.execute_params("INSERT INTO contact_channels VALUES ($1, $2)", [
        Text(account),
        Text(channel),
      ]),
    )
  }
  let mut decoded = 0
  let contacts = PgTable::new(
    name="pg_temp.customer_contact",
    id_column="account_id",
    columns=["channel"],
    decode=row => {
      decoded = decoded + 1
      @db.row_text(row, "channel")
    },
  )
  assert_eq(contacts.find(conn, @db.Text("missing")), None)
  assert_eq(contacts.find(conn, @db.Text("solo")), Some("chat"))

  let outcome = contacts.find(conn, @db.Text("O'Brien")).unwrap_or("none") catch {
      PgError::Invalid(message) if message.contains("multiple rows") =>
        "ambiguous"
      e => raise e
    }
  assert_eq((outcome, decoded), ("ambiguous", 1))
  assert_eq(
    contacts.count_where(conn, [@db.Eq("account_id", @db.Text("O'Brien"))]),
    2L,
  )
}
