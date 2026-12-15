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

///|
async test "PostgreSQL migration preserves SQLSTATE for SQL and ledger failures" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let table = "pg_temp.shanhai_error_meta"
  ignore(
    conn.execute(
      "CREATE TEMP TABLE shanhai_error_meta (version bigint PRIMARY KEY CONSTRAINT supported_version CHECK (version < 3), name text NOT NULL, checksum text NOT NULL, applied_at bigint NOT NULL)",
    ),
  )
  ignore(
    conn.execute(
      "CREATE TEMP TABLE shanhai_steps (id int CONSTRAINT migration_item_key PRIMARY KEY)",
    ),
  )
  let first = @db.Migration::new(
    version=1L,
    name="first",
    sql="INSERT INTO pg_temp.shanhai_steps VALUES (1)",
  )
  let duplicate = @db.Migration::new(
    version=2L,
    name="duplicate",
    sql="INSERT INTO pg_temp.shanhai_steps VALUES (2); INSERT INTO pg_temp.shanhai_steps VALUES (1)",
  )
  let denied = @db.Migration::new(
    version=3L,
    name="ledger denied",
    sql="INSERT INTO pg_temp.shanhai_steps VALUES (3)",
  )
  let errors = []
  for step in [duplicate, denied] {
    let result = try {
      ignore(migrate(conn, [first, step], table~, create_table=false))
      ("no error", "")
    } catch {
      PgError::Server(code~, message~) => (code, message)
      PgError::Invalid(_) => ("Invalid", "")
      e => raise e
    }
    errors.push(result)
  }
  assert_eq(errors.map(error => error.0), ["23505", "23514"])
  assert_true(errors[0].1.contains("migration_item_key"))
  assert_true(errors[1].1.contains("supported_version"))
  assert_eq(conn.query("SELECT version FROM pg_temp.shanhai_error_meta"), [
    [Some("1")],
  ])
  assert_eq(conn.query("SELECT id FROM pg_temp.shanhai_steps"), [[Some("1")]])

  let corrected = @db.Migration::new(
    version=2L,
    name="corrected",
    sql="INSERT INTO pg_temp.shanhai_steps VALUES (2)",
  )
  let reapplied = migrate(conn, [first, corrected], table~, create_table=false)
  assert_eq(reapplied.map(step => (step.version, step.applied)), [
    (1L, false),
    (2L, true),
  ])
}
