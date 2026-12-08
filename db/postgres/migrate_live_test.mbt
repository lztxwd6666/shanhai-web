///|
/// PostgreSQL migration integration tests.

///|
async test "migrations apply once and reject edits" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  // A session-local migration table keeps the developer database clean.
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_mig_meta (version BIGINT PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL DEFAULT '', applied_at BIGINT NOT NULL)",
    ) catch {
      _ => fail("temp table")
    },
  )
  let migrations = [
    @db.Migration::new(
      version=1L,
      name="create-a",
      sql="CREATE TEMPORARY TABLE shanhai_mig_a (id int)",
    ),
    @db.Migration::new(
      version=2L,
      name="create-b",
      sql="CREATE TEMPORARY TABLE shanhai_mig_b (id int)",
    ),
  ]
  let first = migrate(
    conn,
    migrations,
    table="shanhai_mig_meta",
    create_table=false,
  ) catch {
    _ => fail("first run")
  }
  assert_eq(first.length(), 2)
  assert_eq(first[0].applied, true)
  assert_eq(first[1].applied, true)
  let second = migrate(
    conn,
    migrations,
    table="shanhai_mig_meta",
    create_table=false,
  ) catch {
    _ => fail("second run")
  }
  assert_eq(second[0].applied, false)
  assert_eq(second[1].applied, false)
  let edited = [
    @db.Migration::new(
      version=1L,
      name="create-a",
      sql="CREATE TEMPORARY TABLE shanhai_mig_a (id int, extra int)",
    ),
  ]
  let rejected = try {
    ignore(migrate(conn, edited, table="shanhai_mig_meta", create_table=false))
    false
  } catch {
    Invalid(_) => true
    _ => false
  }
  assert_true(rejected)
}
