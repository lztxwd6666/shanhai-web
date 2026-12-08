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
/// Apply every migration newer than the recorded state, in version order.
///
/// Each migration runs inside its own transaction: a later failure does not undo
/// earlier ones, which is the standard behaviour and the only one that keeps the
/// recorded state truthful. The returned list reports every migration and whether
/// this run applied it.
pub fn run(
  conn : Conn,
  migrations : Array[Migration],
) -> Array[Applied] raise MigrationError {
  // Sorting here (not trusting the caller) is what makes "apply in version
  // order" true even when the array was built by hand.
  let ordered = sort_migrations(migrations)
  // Reject duplicates before touching the database: a duplicate version means
  // one of the two would silently never run.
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
  conn.exec(
    "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL DEFAULT '', applied_at INTEGER NOT NULL)",
  ) catch {
    e => raise MigrationError::Db(e.to_string())
  }
  // A 1.0 table has no checksum column; add it without disturbing rows that
  // already ran. Their empty checksum means "recorded before checksums", and
  // the first run after the upgrade backfills it.
  let has_checksum = table_has_column(conn, "schema_migrations", "checksum") catch {
    e => raise MigrationError::Db(e.to_string())
  }
  if !has_checksum {
    conn.exec(
      "ALTER TABLE schema_migrations ADD COLUMN checksum TEXT NOT NULL DEFAULT ''",
    ) catch {
      e => raise MigrationError::Db(e.to_string())
    }
  }
  let applied = read_applied(conn) catch {
    e => raise MigrationError::Db(e.to_string())
  }
  let results = []
  for m in ordered {
    let checksum = checksum_of(m.sql)
    let applied_now = match recorded_checksum(applied, m.version) {
      Some(recorded) => verify_applied(conn, m, checksum, recorded)
      None => apply_migration(conn, m, checksum)
    }
    results.push({ version: m.version, name: m.name, applied: applied_now, })
  }
  results
}

///|
/// Verify an already-applied migration's checksum, backfilling a pre-checksum
/// row. Returns `false` because nothing was applied in this run.
fn verify_applied(
  conn : Conn,
  migration : Migration,
  checksum : String,
  recorded : String,
) -> Bool raise MigrationError {
  if recorded != "" && recorded != checksum {
    raise MigrationError::Modified(version=migration.version)
  }
  if recorded == "" {
    // Backfill for a row that predates the column, so a later edit is caught.
    conn.exec(
      "UPDATE schema_migrations SET checksum = '" +
      checksum +
      "' WHERE version = " +
      migration.version.to_string(),
    ) catch {
      e => raise MigrationError::Db(e.to_string())
    }
  }
  false
}

///|
/// Apply one migration and record it, in one transaction. Returns `true`.
fn apply_migration(
  conn : Conn,
  migration : Migration,
  checksum : String,
) -> Bool raise MigrationError {
  conn.transaction(fn(c) -> Unit raise {
    c.exec(migration.sql)
    let insert = c.prepare(
      "INSERT INTO schema_migrations (version, name, checksum, applied_at) VALUES (?, ?, ?, ?)",
    )
    insert.execute([
      Integer(migration.version),
      Text(migration.name),
      Text(checksum),
      Integer(now_millis()),
    ])
    insert.finalize()
  }) catch {
    e =>
      raise MigrationError::Failed(
        version=migration.version,
        message=e.to_string(),
      )
  }
  true
}

///|
/// The SHA-256 of a migration's SQL, hex-encoded. The digest is over the text
/// as written; normalising it would hide edits the checksum exists to catch.
pub fn checksum_of(sql : String) -> String {
  @util.hex(@util.sha256(@utf8.encode(sql)))
}

///|
/// Whether a table already has `column`, used to upgrade a pre-checksum
/// `schema_migrations` table in place.
fn table_has_column(
  conn : Conn,
  table : String,
  column : String,
) -> Bool raise DbError {
  let stmt = conn.prepare("PRAGMA table_info(" + table + ")")
  errdefer stmt.finalize()
  let mut hit = false
  for ;; {
    match stmt.step() {
      StepResult::Done => break
      StepResult::Row =>
        match stmt.column_value(1).as_text() {
          Some(name) => if name == column { hit = true }
          None => ()
        }
    }
  }
  stmt.finalize()
  hit
}

///|
/// Milliseconds since the Unix epoch.
fn now_millis() -> Int64 {
  @util.now_millis()
}

///|
/// The versions and checksums already recorded.
fn read_applied(conn : Conn) -> Array[(Int64, String)] raise DbError {
  let stmt = conn.prepare("SELECT version, checksum FROM schema_migrations")
  let out = []
  for ;; {
    match stmt.step() {
      StepResult::Done => break
      StepResult::Row => {
        let version = stmt.column_value(0).as_int()
        let checksum = stmt.column_value(1).as_text()
        match (version, checksum) {
          (Some(v), Some(c)) => out.push((v, c))
          (Some(v), None) => out.push((v, ""))
          _ => ()
        }
      }
    }
  }
  stmt.finalize()
  out
}

///|
/// The recorded checksum for `version`, or `None` when it never ran.
fn recorded_checksum(
  applied : Array[(Int64, String)],
  version : Int64,
) -> String? {
  for entry in applied {
    if entry.0 == version {
      return Some(entry.1)
    }
  }
  None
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
  let applied = read_applied(conn) catch { _ => fail("read") }
  assert_eq(applied.length(), 1)
  assert_eq(applied[0].0, 1L)
}
