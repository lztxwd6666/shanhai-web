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
/// The outcome of one migration step.
pub(all) struct Applied {
  version : Int64
  name : String
  applied : Bool
}

///|
/// Migration errors.
#derive(Debug)
pub(all) suberror MigrationError {
  /// The migration table could not be read or written.
  Db(String)
  /// Two migrations share a version.
  DuplicateVersion(Int64)
  /// A migration's SQL failed; the message carries the version and the database
  /// error.
  Failed(version~ : Int64, message~ : String)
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
    "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at INTEGER NOT NULL)",
  ) catch {
    e => raise MigrationError::Db(e.to_string())
  }
  let applied_versions = read_applied(conn) catch {
    e => raise MigrationError::Db(e.to_string())
  }
  let results = []
  for m in ordered {
    let already = applied_versions.contains(m.version)
    if already {
      results.push({ version: m.version, name: m.name, applied: false, })
    } else {
      // One transaction per migration. `transaction` rolls back on any raise.
      conn.transaction(fn(c) -> Unit raise {
        c.exec(m.sql) catch {
          err => raise Failure("migration \{m.version}: \{err.to_string()}")
        }
        let insert = c.prepare(
          "INSERT INTO schema_migrations (version, name, applied_at) VALUES (?, ?, ?)",
        )
        insert.execute([Integer(m.version), Text(m.name), Integer(now_millis())])
        insert.finalize()
      }) catch {
        _ => raise MigrationError::Failed(version=m.version, message=m.name)
      }
      results.push({ version: m.version, name: m.name, applied: true, })
    }
  }
  results
}

///|
/// Milliseconds since the Unix epoch.
fn now_millis() -> Int64 {
  @util.now_millis()
}

///|
/// The versions already recorded.
fn read_applied(conn : Conn) -> Array[Int64] raise DbError {
  let stmt = conn.prepare("SELECT version FROM schema_migrations")
  let out = []
  for ;; {
    match stmt.step() {
      StepResult::Done => break
      StepResult::Row => {
        let value = stmt.column_value(0)
        match value.as_int() {
          Some(v) => out.push(v)
          None => ()
        }
      }
    }
  }
  stmt.finalize()
  out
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
  assert_eq(applied, [1L])
}
