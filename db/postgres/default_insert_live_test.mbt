///|
async test "PostgreSQL typed insert returns the generated integer key of an all-default row" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE docs (Id bigint GENERATED ALWAYS AS IDENTITY (START WITH 11) PRIMARY KEY, body text DEFAULT 'draft')",
    ),
  )
  let docs : PgTable[Unit] = PgTable::new(
    name="pg_temp.docs",
    id_column="Id",
    columns=[],
    decode=_ => abort("insert returns the integer key, not a decoded row"),
  )
  assert_eq(docs.insert(conn, []), 11L)
  assert_eq(docs.insert(conn, []), 12L)

  let writable : PgTable[Unit] = PgTable::new(
    name="pg_temp.docs",
    id_column="Id",
    columns=["body"],
    decode=_ => abort("insert does not call the decoder"),
  )
  assert_eq(writable.insert(conn, [("body", @db.Null)]), 13L)
  assert_eq(conn.query("SELECT id, body FROM docs ORDER BY id"), [
    [Some("11"), Some("draft")],
    [Some("12"), Some("draft")],
    [Some("13"), None],
  ])
}
