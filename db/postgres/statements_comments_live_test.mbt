///|
async test "simple PostgreSQL query accepts a trailing comment but rejects two actual statements" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  assert_eq(conn.query("SELECT 7 AS value; -- a trailing note"), [[Some("7")]])
  assert_eq(conn.query("/* first */ SELECT 8; /* last */"), [[Some("8")]])
  let refused = try {
    ignore(conn.query("SELECT 1; /* ordinary note */ SELECT 2"))
    false
  } catch {
    PgError::Protocol(message) => message.contains("multiple statements")
    _ => false
  }
  assert_true(refused)
  assert_eq(conn.query("SELECT 9"), [[Some("9")]])
}

///|
async test "PostgreSQL migration keeps SQL statements around comments and records the original checksum" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let ledger = "pg_temp.note_migrations"
  let sql = "/* put schema first */ CREATE TEMPORARY TABLE note_items (n int); " +
    "/* a standalone note */; -- seed next\nINSERT INTO note_items VALUES (7); -- trailing note"
  let step = @db.Migration::new(version=7L, name="notes", sql~)
  assert_true(migrate(conn, [step], table=ledger)[0].applied)
  assert_eq(conn.query("SELECT n FROM note_items"), [[Some("7")]])
  assert_eq(conn.query("SELECT checksum FROM pg_temp.note_migrations"), [
    [Some(@db.checksum_of(sql))],
  ])
  assert_false(migrate(conn, [step], table=ledger)[0].applied)
}
