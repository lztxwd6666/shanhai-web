///|
async test "PostgreSQL executes a migration file with a UTF-8 BOM without changing its identity" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let ledger = "pg_temp.bom_schema_migrations"
  ignore(
    conn.execute(
      "CREATE TEMP TABLE bom_schema_migrations (version bigint PRIMARY KEY, " +
      "name text NOT NULL, checksum text NOT NULL, applied_at bigint NOT NULL)",
    ),
  )
  let ddl = "CREATE TEMP TABLE reports (id bigint PRIMARY KEY, label text " +
    "DEFAULT '\u{feff}quarterly')"
  let with_bom = @db.Migration::new(
    version=1L,
    name="reports",
    sql="\u{feff}" + ddl,
  )
  let applied = migrate(conn, [with_bom], table=ledger, create_table=false) catch {
    PgError::Server(code~, message~) => fail(code + ": " + message)
    e => raise e
  }
  assert_eq(applied.map(step => step.applied), [true])
  ignore(conn.execute_params("INSERT INTO reports (id) VALUES ($1)", [Int(2L)]))
  assert_eq(
    conn.query_params("SELECT label FROM reports WHERE id = $1", [Int(2L)]),
    [[Some("\u{feff}quarterly")]],
  )
  let rerun = migrate(conn, [with_bom], table=ledger, create_table=false)
  assert_eq(rerun.map(step => step.applied), [false])
  let recorded = conn.query_params(
    "SELECT checksum FROM " + ledger + " WHERE version = $1",
    [Int(1L)],
  )
  assert_eq(recorded, [[Some(@db.checksum_of(with_bom.sql()))]])
  let plain = @db.Migration::new(version=1L, name="reports", sql=ddl)
  assert_eq(
    migration_status(conn, [with_bom], table=ledger)[0].state,
    @db.Verified,
  )
  assert_eq(migration_status(conn, [plain], table=ledger)[0].state, @db.Changed)
}
