///|
/// The two sessions use separate temporary ledgers. Holding the first
/// runner's outer transaction open must block both entry points on the other
/// connection, even when the ledger has a different name.
async fn expect_migration_lock(
  conn : Conn,
  steps : Array[@db.Migration],
  create_table~ : Bool,
) -> Unit {
  let stage = if create_table { "bootstrap" } else { "step" }
  let prior = conn.query("SHOW lock_timeout")
  // Restrict the short deadline to the expected contention. A successful
  // retry may have to wait behind another migration suite in this database.
  conn.transaction(async fn(c) {
    ignore(c.execute("SET LOCAL lock_timeout = '100ms'"))
    let code = try {
      ignore(migrate(c, steps, table="pg_temp.shanhai_lock_b", create_table~))
      "not locked"
    } catch {
      PgError::Server(code~, ..) => code
      e => raise e
    }
    assert_eq(code, "55P03", msg=stage + ": expected lock timeout, got " + code)
  })
  assert_eq(
    conn.query("SHOW lock_timeout"),
    prior,
    msg=stage + ": leaked lock_timeout",
  )
}

///|
async fn run_lock_fixture(
  conn : Conn,
  steps : Array[@db.Migration],
  table~ : String,
  create_table~ : Bool = true,
) -> Array[@db.Applied] {
  migrate(conn, steps, table~, create_table~) catch {
    PgError::Server(code~, message~) => {
      let stage = if create_table { "bootstrap" } else { "step" }
      fail(stage + " " + table + ": SQLSTATE " + code + " " + message)
    }
    e => raise e
  }
}

///|
async test "PostgreSQL migration bootstrap and each step hold a transaction lock" {
  guard local_pg() is Some(a) else { return }
  defer a.close()
  let b = pg_connect(Prefer)
  defer b.close()
  let ledger = "pg_temp.shanhai_lock_a"
  let steps = [
    @db.Migration::new(
      version=1L,
      name="one",
      sql="CREATE TEMPORARY TABLE shanhai_lock_step (id int)",
    ),
  ]
  ignore(a.execute("BEGIN"))
  ignore(run_lock_fixture(a, [], table=ledger))
  expect_migration_lock(b, [], create_table=true)
  ignore(a.execute("COMMIT"))
  ignore(run_lock_fixture(b, [], table="pg_temp.shanhai_lock_b"))
  ignore(a.execute("BEGIN"))
  ignore(run_lock_fixture(a, steps, table=ledger, create_table=false))
  expect_migration_lock(b, steps, create_table=false)
  ignore(a.execute("ROLLBACK"))
  let retried = run_lock_fixture(
    b,
    steps,
    table="pg_temp.shanhai_lock_b",
    create_table=false,
  )
  assert_true(retried[0].applied)
  let rolled_back = run_lock_fixture(a, steps, table=ledger, create_table=false)
  assert_true(rolled_back[0].applied)
}

///|
async test "PostgreSQL rechecks a version recorded after startup and backfills its checksum" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let table = "pg_temp.shanhai_refresh_meta"
  let first = @db.Migration::new(
    version=1L,
    name="one",
    sql="CREATE TEMPORARY TABLE shanhai_refresh (id int); " +
      "INSERT INTO pg_temp.shanhai_refresh_meta (version, name, applied_at) VALUES (2, 'two', 0)",
  )
  let next = @db.Migration::new(
    version=2L,
    name="two",
    sql="CREATE TEMPORARY TABLE shanhai_refresh (id int)",
  )
  let rows = migrate(conn, [next, first], table~)
  assert_eq(rows.map(step => step.applied), [true, false])
  let recorded = conn.query(
    "SELECT checksum FROM pg_temp.shanhai_refresh_meta WHERE version = 2",
  )
  assert_eq(recorded[0][0], Some(@db.checksum_of(next.sql())))
}

///|
async test "PostgreSQL rolls back an unrecorded step but keeps its predecessor committed" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let table = "pg_temp.shanhai_rule_meta"
  let first = @db.Migration::new(
    version=1L,
    name="one",
    sql="CREATE TEMPORARY TABLE shanhai_first (id int)",
  )
  let next = @db.Migration::new(
    version=2L,
    name="two",
    sql="CREATE TEMPORARY TABLE shanhai_second (id int); " +
      "CREATE RULE skip_ledger AS ON INSERT TO pg_temp.shanhai_rule_meta DO INSTEAD NOTHING",
  )
  let failed = try {
    ignore(migrate(conn, [first, next], table~))
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(failed)
  let rows = conn.query(
    "SELECT version, to_regclass('pg_temp.shanhai_first') IS NOT NULL, " +
    "to_regclass('pg_temp.shanhai_second') IS NULL FROM pg_temp.shanhai_rule_meta",
  )
  assert_eq(rows, [[Some("1"), Some("t"), Some("t")]])
}

///|
async test "PostgreSQL rejects a skipped checksum backfill and an empty missing ledger" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let table = "pg_temp.shanhai_backfill_meta"
  let missing = try {
    ignore(migrate(conn, [], table~, create_table=false))
    false
  } catch {
    PgError::Server(code~, ..) => code == "42P01"
    _ => false
  }
  assert_true(missing)
  ignore(migrate(conn, [], table~))
  ignore(
    conn.execute(
      "INSERT INTO pg_temp.shanhai_backfill_meta (version, name, applied_at) VALUES (1, 'one', 0)",
    ),
  )
  ignore(
    conn.execute(
      "CREATE RULE skip_backfill AS ON UPDATE TO pg_temp.shanhai_backfill_meta DO INSTEAD NOTHING",
    ),
  )
  let step = @db.Migration::new(version=1L, name="one", sql="SELECT 1")
  let failed = try {
    ignore(migrate(conn, [step], table~, create_table=false))
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(failed)
}
