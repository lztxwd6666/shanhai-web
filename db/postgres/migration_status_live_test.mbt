///|
async test "migration status reads a custom ledger without advisory locks or backfill" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let table = "pg_temp.sh_status"
  let large = 9007199254740993L
  ignore(
    migrate(
      conn,
      [
        @db.Migration::new(version=4L, name="old", sql="SELECT 4"),
        @db.Migration::new(version=large, name="original", sql="SELECT 5"),
      ],
      table~,
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO pg_temp.sh_status (version, name, applied_at) VALUES (2, 'retired', 0), (3, 'legacy', 0)",
    ),
  )
  ignore(conn.execute("BEGIN READ ONLY"))
  let plan = [
    @db.Migration::new(version=large, name="renamed", sql="SELECT 5"),
    @db.Migration::new(version=3L, name="legacy", sql="SELECT 3"),
    @db.Migration::new(version=1L, name="first", sql="SELECT 1"),
    @db.Migration::new(version=4L, name="edited", sql="SELECT 4 "),
  ]
  let report = migration_status(conn, plan, table~)
  assert_eq(report.map(s => (s.version, s.name, s.state)), [
    (1L, "first", @db.Pending),
    (2L, "retired", @db.Unknown),
    (3L, "legacy", @db.Unverified),
    (4L, "edited", @db.Changed),
    (large, "renamed", @db.Verified),
  ])
  assert_eq(
    conn.query("SELECT checksum FROM pg_temp.sh_status WHERE version = 3"),
    [[Some("")]],
  )
  assert_eq(
    conn.query(
      "SELECT count(*) FROM pg_locks WHERE pid = pg_backend_pid() AND locktype = 'advisory'",
    ),
    [[Some("0")]],
  )
  ignore(conn.execute("COMMIT"))
}

///|
async test "migration status does not create a missing ledger or upgrade a legacy ledger" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let table = "pg_temp.sh_status"
  for code in ["42P01", "42703"] {
    if code == "42703" {
      ignore(
        conn.execute("CREATE TEMP TABLE sh_status (version bigint, name text)"),
      )
    }
    let found = try {
      ignore(migration_status(conn, [], table~))
      "no error"
    } catch {
      PgError::Server(code~, ..) => code
      _ => "unexpected error"
    }
    assert_eq(found, code)
  }
  ignore(conn.execute("ALTER TABLE pg_temp.sh_status ADD COLUMN checksum text"))
  ignore(
    conn.execute("INSERT INTO pg_temp.sh_status VALUES (1,'a',''), (1,'b','')"),
  )
  let duplicate = try {
    ignore(migration_status(conn, [], table~))
    false
  } catch {
    PgError::Decode(_) => true
    _ => false
  }
  assert_true(duplicate)
}

///|
async test "migration status rejects malformed ledger names and duplicate plans before I/O" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let step = @db.Migration::new(version=1L, name="one", sql="SELECT 1")
  for (table, plan) in [("pg_temp..ledger", [step]), ("ledger", [step, step])] {
    let invalid = try {
      ignore(migration_status(conn, plan, table~))
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(invalid)
  }
}

///|
async test "migration status rejects nontext checksums instead of assuming a legacy row" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE sh_status (version bigint, name text, checksum bytea)",
    ),
  )
  ignore(conn.execute("INSERT INTO sh_status VALUES (1,'old','x')"))
  let malformed = try {
    ignore(migration_status(conn, [], table="pg_temp.sh_status"))
    false
  } catch {
    PgError::Decode(_) => true
    _ => false
  }
  assert_true(malformed)
}
