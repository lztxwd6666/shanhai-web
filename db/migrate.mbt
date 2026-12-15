///|
/// Schema migrations.
///
/// A migration is a named, ordered step that changes the schema once. The runner
/// records which steps have run in a `schema_migrations` table and applies the
/// rest in one transaction per step, so a failure leaves the schema at the last
/// good step rather than half-applied.
///
/// This is deliberately not a DSL: a migration is SQL text. A DSL would need a
/// parser, a differ, and a way to express every database's DDL, and it would
/// still be the SQL that a reviewer has to check.
pub struct Migration {
  version : Int64
  name : String
  sql : String
}

///|
/// A migration, named by its version (a monotonically increasing integer) and a
/// human label.
pub fn Migration::new(
  version~ : Int64,
  name~ : String,
  sql~ : String,
) -> Migration {
  { version, name, sql, }
}

///|
/// The migration's version.
pub fn Migration::version(self : Migration) -> Int64 {
  self.version
}

///|
/// The migration's human label.
pub fn Migration::name(self : Migration) -> String {
  self.name
}

///|
/// The migration's SQL.
pub fn Migration::sql(self : Migration) -> String {
  self.sql
}

///|
/// The outcome of one migration step.
pub(all) struct Applied {
  version : Int64
  name : String
  applied : Bool
}

///|
/// A stable description, used when a driver wraps the error in its own type.
pub fn MigrationError::to_string(self : MigrationError) -> String {
  match self {
    Db(m) => "migration db: " + m
    DuplicateVersion(v) => "duplicate migration version " + v.to_string()
    Failed(version~, message~) =>
      "migration " + version.to_string() + " failed: " + message
    Modified(version~) => "migration " + version.to_string() + " was modified"
  }
}

///|
/// Migration errors.
#derive(Debug)
pub(all) suberror MigrationError {
  /// The migration table could not be read or written.
  Db(String)
  /// Two migrations share a version.
  DuplicateVersion(Int64)
  /// A migration's SQL failed; the message carries the database error.
  Failed(version~ : Int64, message~ : String)
  /// An applied migration's SQL changed after it ran. Re-running it would
  /// diverge from the recorded schema, so the runner refuses.
  Modified(version~ : Int64)
}

///|
/// Apply missing migrations in version order. On a fresh connection, each
/// step acquires the SQLite writer lock before reading its recorded version.
/// A later failure leaves earlier commits intact. If the caller already has
/// a transaction, its savepoints and final commit govern all the steps.
pub fn run(
  conn : Conn,
  migrations : Array[Migration],
) -> Array[Applied] raise MigrationError {
  let ordered = order(migrations)
  // Serialize inspection and upgrade too: otherwise two runners can both
  // decide an old table needs ALTER TABLE before either one writes.
  conn.transaction(fn(c) -> Unit raise {
    c.exec(
      "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL DEFAULT '', applied_at INTEGER NOT NULL)",
    )
    if !has_checksum_column(c) {
      c.exec(
        "ALTER TABLE schema_migrations ADD COLUMN checksum TEXT NOT NULL DEFAULT ''",
      )
    }
  }) catch {
    e => raise MigrationError::Db(e.to_string())
  }
  let results = []
  for m in ordered {
    let applied = apply_migration(conn, m, checksum_of(m.sql))
    results.push({ version: m.version, name: m.name, applied, })
  }
  results
}

///|
/// A different runner may have committed this exact version while we were
/// waiting for BEGIN IMMEDIATE. Check and write under the same lock.
fn apply_migration(
  conn : Conn,
  migration : Migration,
  checksum : String,
) -> Bool raise MigrationError {
  conn.transaction(fn(c) -> Bool raise {
    let recorded = recorded_checksum(c, migration.version) catch {
      e => raise MigrationError::Db(e.to_string())
    }
    if recorded is Some(existing) {
      if existing != "" && existing != checksum {
        raise MigrationError::Modified(version=migration.version)
      }
      if existing == "" {
        backfill_checksum(c, migration.version, checksum) catch {
          e => raise MigrationError::Db(e.to_string())
        }
      }
      return false
    }
    c.exec(migration.sql)
    let insert = c.prepare(
      "INSERT INTO schema_migrations (version, name, checksum, applied_at) VALUES (?, ?, ?, ?)",
    )
    defer insert.finalize()
    insert.execute([
      Integer(migration.version),
      Text(migration.name),
      Text(checksum),
      Integer(@util.now_millis()),
    ])
    guard c.changes() == 1L else {
      raise DbError::Step("migration was not recorded")
    }
    true
  }) catch {
    MigrationError::_ as e => raise e
    e =>
      raise MigrationError::Failed(
        version=migration.version,
        message=e.to_string(),
      )
  }
}

///|
fn backfill_checksum(
  conn : Conn,
  version : Int64,
  checksum : String,
) -> Unit raise DbError {
  let stmt = conn.prepare(
    "UPDATE schema_migrations SET checksum = ? WHERE version = ?",
  )
  defer stmt.finalize()
  stmt.execute([Text(checksum), Integer(version)])
  guard conn.changes() == 1L else {
    raise DbError::Step("migration checksum was not recorded")
  }
}

///|
/// The SHA-256 of a migration's SQL, hex-encoded. The digest is over the text
/// as written; normalising it would hide edits the checksum exists to catch.
pub fn checksum_of(sql : String) -> String {
  @util.hex(@util.sha256(@utf8.encode(sql)))
}

///|
/// Whether a legacy migration ledger needs an in-place upgrade.
fn has_checksum_column(conn : Conn) -> Bool raise DbError {
  let stmt = conn.prepare("PRAGMA table_info(schema_migrations)")
  defer stmt.finalize()
  while stmt.step() is StepResult::Row {
    if stmt.column_value(1).as_text() is Some(name) &&
      name.to_lower() == "checksum" {
      return true
    }
  }
  false
}

///|
/// Query one version under the writer lock. Read a second record so a
/// legacy ledger without a unique constraint cannot hide conflicting rows.
fn recorded_checksum(conn : Conn, version : Int64) -> String? raise DbError {
  let stmt = conn.prepare(
    "SELECT checksum FROM schema_migrations WHERE version = ? LIMIT 2",
  )
  defer stmt.finalize()
  match stmt.all([Integer(version)]) {
    [] => None
    [row] =>
      match row.at(0) {
        Some(Text(checksum)) => Some(checksum)
        Some(Null) => Some("")
        _ => raise DbError::Decode("migration checksum is not text")
      }
    _ =>
      raise DbError::Decode(
        "duplicate migration ledger version: " + version.to_string(),
      )
  }
}

///|
/// Sort by version and reject duplicates before any database work. Drivers
/// that are not SQLite use this to share the ordering rule.
pub fn order(
  migrations : Array[Migration],
) -> Array[Migration] raise MigrationError {
  let ordered = sort_migrations(migrations)
  let mut previous : Int64? = None
  for m in ordered {
    match previous {
      Some(v) =>
        if m.version == v {
          raise MigrationError::DuplicateVersion(m.version)
        }
      None => ()
    }
    previous = Some(m.version)
  }
  ordered
}

///|
fn sort_migrations(migrations : Array[Migration]) -> Array[Migration] {
  let items = migrations.copy()
  let n = items.length()
  let mut i = 1
  while i < n {
    let cur = items[i]
    let mut j = i
    while j > 0 && items[j - 1].version > cur.version {
      items[j] = items[j - 1]
      j = j - 1
    }
    items[j] = cur
    i = i + 1
  }
  items
}

///|
test "migrations apply once, in order, and are idempotent" {
  let conn = Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let migrations = [
    Migration::new(
      version=2L,
      name="add-email",
      sql="ALTER TABLE users ADD COLUMN email TEXT",
    ),
    Migration::new(
      version=1L,
      name="create-users",
      sql="CREATE TABLE users (id INTEGER PRIMARY KEY)",
    ),
  ]
  let first = run(conn, migrations) catch { _ => fail("run") }
  assert_eq(first.length(), 2)
  // Applied in version order regardless of input order.
  assert_eq(first[0].version, 1L)
  assert_eq(first[0].applied, true)
  assert_eq(first[1].version, 2L)
  // A second run applies nothing.
  let second = run(conn, migrations) catch { _ => fail("rerun") }
  assert_eq(second[0].applied, false)
  assert_eq(second[1].applied, false)
}

///|
test "a duplicate version is rejected" {
  let conn = Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let migrations = [
    Migration::new(version=1L, name="a", sql="CREATE TABLE a (x)"),
    Migration::new(version=1L, name="b", sql="CREATE TABLE b (x)"),
  ]
  let r = try {
    ignore(run(conn, migrations))
    false
  } catch {
    MigrationError::DuplicateVersion(_) => true
    _ => false
  }
  assert_true(r)
}

///|
test "a failing migration leaves the schema at the last good step" {
  let conn = Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let migrations = [
    Migration::new(version=1L, name="ok", sql="CREATE TABLE good (x)"),
    Migration::new(version=2L, name="bad", sql="THIS IS NOT SQL"),
  ]
  let r = try {
    ignore(run(conn, migrations))
    false
  } catch {
    MigrationError::Failed(_) => true
    _ => false
  }
  assert_true(r)
  // The first migration is recorded, the second is not.
  assert_eq(recorded_checksum(conn, 1L), Some(checksum_of(migrations[0].sql)))
  assert_eq(recorded_checksum(conn, 2L), None)
}
