///|
/// Typed table CRUD tests.

///|
struct User {
  id : Int64
  name : String
  age : Int64
}

///|
fn decode_user(row : @db.Row) -> User? {
  let id = @db.row_int(row, "id")
  let name = @db.row_text(row, "name")
  let age = @db.row_int(row, "age")
  match (id, name, age) {
    (Some(id), Some(name), Some(age)) => Some({ id, name, age, })
    _ => None
  }
}

///|
fn user_table() -> @db.Table[User] raise @db.DbError {
  @db.Table::new(
    name="users",
    id_column="id",
    columns=["id", "name", "age"],
    decode=decode_user,
  )
}

///|
test "table CRUD round trips" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, age INTEGER NOT NULL)",
  ) catch {
    _ => fail("create")
  }
  let users = user_table() catch { _ => fail("table") }
  let id = users.insert(conn, [
    ("name", @db.Text("ada")),
    ("age", @db.Integer(36L)),
  ]) catch {
    _ => fail("insert")
  }
  assert_eq(id, 1L)
  let found = users.find(conn, @db.Integer(id)) catch { _ => fail("find") }
  match found {
    Some(u) => {
      assert_eq(u.id, 1L)
      assert_eq(u.name, "ada")
      assert_eq(u.age, 36L)
    }
    None => fail("not found")
  }
  assert_eq(users.count(conn) catch { _ => fail("count") }, 1L)
  let listed = users.list(conn) catch { _ => fail("list") }
  assert_eq(listed.length(), 1)
  let changed = users.update(conn, @db.Integer(id), [("age", @db.Integer(37L))]) catch {
    _ => fail("update")
  }
  assert_eq(changed, 1L)
  let again = users.find(conn, @db.Integer(id)) catch { _ => fail("find2") }
  match again {
    Some(u) => assert_eq(u.age, 37L)
    None => fail("missing after update")
  }
  let removed = users.delete(conn, @db.Integer(id)) catch {
    _ => fail("delete")
  }
  assert_eq(removed, 1L)
  assert_eq(users.count(conn) catch { _ => fail("count2") }, 0L)
}

///|
test "an undecodable row is an error, not a skip" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)",
  ) catch {
    _ => fail("create")
  }
  conn.exec("INSERT INTO users (id, name, age) VALUES (1, NULL, 1)") catch {
    _ => fail("insert")
  }
  let users = user_table() catch { _ => fail("table") }
  let failed = try {
    ignore(users.list(conn))
    false
  } catch {
    @db.DbError::Decode(_) => true
    _ => false
  }
  assert_true(failed)
}

///|
test "a table name that is not a plain identifier is refused" {
  let refused = try {
    let _table : @db.Table[User] = @db.Table::new(
      name="users; DROP TABLE users",
      id_column="id",
      columns=["id"],
      decode=fn(_row : @db.Row) -> User? { None },
    )
    let _ = _table
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "a qualified column name is refused, a qualified table name is not" {
  let refused = try {
    let _table : @db.Table[User] = @db.Table::new(
      name="users",
      id_column="id",
      columns=["users.id"],
      decode=fn(_row : @db.Row) -> User? { None },
    )
    let _ = _table
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
  let refused_id = try {
    let _table : @db.Table[User] = @db.Table::new(
      name="users",
      id_column="users.id",
      columns=["id"],
      decode=fn(_row : @db.Row) -> User? { None },
    )
    let _ = _table
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused_id)
  let accepted = @db.Table::new(
    name="public.users",
    id_column="id",
    columns=["id", "name"],
    decode=fn(_row : @db.Row) -> User? { None },
  ) catch {
    _ => fail("table")
  }
  ignore(accepted)
}

///|
/// A row with a server-generated key and a server-filled column.
struct Doc {
  id : Int64
  name : String?
  audit : String?
  created_at : String?
}

///|
fn decode_doc(row : @db.Row) -> Doc? {
  match @db.row_int(row, "id") {
    Some(id) =>
      Some({
        id,
        name: @db.row_text(row, "name"),
        audit: @db.row_text(row, "audit"),
        created_at: @db.row_text(row, "created_at"),
      })
    None => None
  }
}

///|
/// A row carrying a version column, for the optimistic-lock guard.
struct Revision {
  id : Int64
  name : String
  version : Int64
}

///|
fn decode_revision(row : @db.Row) -> Revision? {
  let id = @db.row_int(row, "id")
  let name = @db.row_text(row, "name")
  let version = @db.row_int(row, "version")
  match (id, name, version) {
    (Some(id), Some(name), Some(version)) => Some({ id, name, version, })
    _ => None
  }
}

///|
/// `RETURNING` arrived in SQLite 3.35 (2021). An older host cannot run the
/// insert_get path at all, so the test says so instead of failing.
fn sqlite_supports_returning(conn : @db.Conn) -> Bool {
  let stmt = conn.prepare("SELECT sqlite_version() AS v") catch {
    _ => return false
  }
  defer stmt.finalize()
  let row = stmt.first([]) catch { _ => return false }
  let text = match row {
    Some(r) => @db.row_text(r, "v")
    None => None
  }
  match text {
    Some(version) => {
      let parts = version.split(".").collect()
      if parts.length() < 2 {
        return false
      }
      let major = @string.parse_int(parts[0]) catch { _ => return false }
      let minor = @string.parse_int(parts[1]) catch { _ => return false }
      major > 3 || (major == 3 && minor >= 35)
    }
    None => false
  }
}

///|
test "insert_get returns the row the server made" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  if !sqlite_supports_returning(conn) {
    println("skipping: SQLite 3.35 or newer is required for RETURNING")
    return
  }
  conn.exec(
    "CREATE TABLE docs (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, audit TEXT, created_at TEXT NOT NULL DEFAULT 'epoch')",
  ) catch {
    _ => fail("create")
  }
  let docs = @db.Table::new(
    name="docs",
    id_column="id",
    columns=["id", "name", "audit", "created_at"],
    decode=decode_doc,
  ) catch {
    _ => fail("table")
  }
  let inserted = docs.insert_get(conn, [("name", @db.Text("ada"))]) catch {
    _ => fail("insert_get")
  }
  assert_eq(inserted.id, 1L)
  assert_eq(inserted.name, Some("ada"))
  assert_eq(inserted.created_at, Some("epoch"))
  let found = docs.find(conn, @db.Integer(1L)) catch { _ => fail("find") }
  match found {
    Some(doc) => {
      assert_eq(doc.id, 1L)
      assert_eq(doc.name, Some("ada"))
      assert_eq(doc.created_at, Some("epoch"))
    }
    None => fail("not found")
  }
}

///|
test "an AFTER INSERT trigger is not visible in the returned row" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  if !sqlite_supports_returning(conn) {
    println("skipping: SQLite 3.35 or newer is required for RETURNING")
    return
  }
  conn.exec(
    "CREATE TABLE docs (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, audit TEXT)",
  ) catch {
    _ => fail("create")
  }
  conn.exec(
    "CREATE TRIGGER docs_audit AFTER INSERT ON docs BEGIN UPDATE docs SET audit = 'by-trigger' WHERE id = NEW.id; END",
  ) catch {
    _ => fail("trigger")
  }
  let docs = @db.Table::new(
    name="docs",
    id_column="id",
    columns=["id", "name", "audit"],
    decode=decode_doc,
  ) catch {
    _ => fail("table")
  }
  let inserted = docs.insert_get(conn, [("name", @db.Text("ada"))]) catch {
    _ => fail("insert_get")
  }
  // RETURNING is evaluated before the AFTER trigger runs.
  assert_eq(inserted.audit, None)
  let found = docs.find(conn, @db.Integer(1L)) catch { _ => fail("find") }
  match found {
    Some(doc) => assert_eq(doc.audit, Some("by-trigger"))
    None => fail("not found")
  }
}

///|
test "a table of server-generated columns can be inserted and read back" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  if !sqlite_supports_returning(conn) {
    println("skipping: SQLite 3.35 or newer is required for RETURNING")
    return
  }
  conn.exec(
    "CREATE TABLE audits (id INTEGER PRIMARY KEY AUTOINCREMENT, created_at TEXT NOT NULL DEFAULT 'epoch')",
  ) catch {
    _ => fail("create")
  }
  let audits = @db.Table::new(
    name="audits",
    id_column="id",
    columns=["id", "created_at"],
    decode=decode_doc,
  ) catch {
    _ => fail("table")
  }
  let inserted = audits.insert_get(conn, []) catch { _ => fail("insert_get") }
  assert_eq(inserted.id, 1L)
  assert_eq(inserted.created_at, Some("epoch"))
  assert_eq(audits.count(conn) catch { _ => fail("count") }, 1L)
}

///|
test "insert_get on a table with no columns is refused" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  let empty = @db.Table::new(name="docs", id_column="id", columns=[], decode=fn(
    _row : @db.Row,
  ) -> User? {
    None
  }) catch {
    _ => fail("table")
  }
  let refused = try {
    ignore(empty.insert_get(conn, []))
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "an update guarded by a stale version changes nothing" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec(
    "CREATE TABLE revisions (id INTEGER PRIMARY KEY, name TEXT NOT NULL, version INTEGER NOT NULL)",
  ) catch {
    _ => fail("create")
  }
  conn.exec("INSERT INTO revisions VALUES (1, 'old', 1)") catch {
    _ => fail("seed")
  }
  let revisions = @db.Table::new(
    name="revisions",
    id_column="id",
    columns=["id", "name", "version"],
    decode=decode_revision,
  ) catch {
    _ => fail("table")
  }
  let first = revisions.update_where(
    conn,
    [("name", @db.Text("new")), ("version", @db.Integer(2L))],
    [
      @db.Predicate::Eq("id", @db.Integer(1L)),
      @db.Predicate::Eq("version", @db.Integer(1L)),
    ],
  ) catch {
    _ => fail("update")
  }
  assert_eq(first, 1L)
  let stale = revisions.update_where(
    conn,
    [("name", @db.Text("newer")), ("version", @db.Integer(3L))],
    [
      @db.Predicate::Eq("id", @db.Integer(1L)),
      @db.Predicate::Eq("version", @db.Integer(1L)),
    ],
  ) catch {
    _ => fail("update")
  }
  assert_eq(stale, 0L)
  let found = revisions.find(conn, @db.Integer(1L)) catch { _ => fail("find") }
  match found {
    Some(row) => {
      assert_eq(row.id, 1L)
      assert_eq(row.name, "new")
      assert_eq(row.version, 2L)
    }
    None => fail("not found")
  }
}

///|
test "a soft delete guard fires once and then stops" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE soft (id INTEGER PRIMARY KEY, deleted_at TEXT)") catch {
    _ => fail("create")
  }
  conn.exec("INSERT INTO soft VALUES (1, NULL)") catch {
    _ => fail("seed")
  }
  let soft = @db.Table::new(
    name="soft",
    id_column="id",
    columns=["id", "deleted_at"],
    decode=fn(_row : @db.Row) -> User? { None },
  ) catch {
    _ => fail("table")
  }
  let first = soft.update_where(conn, [("deleted_at", @db.Text("now"))], [
    @db.Predicate::Eq("id", @db.Integer(1L)),
    @db.Predicate::IsNull("deleted_at"),
  ]) catch {
    _ => fail("update")
  }
  assert_eq(first, 1L)
  let second = soft.update_where(conn, [("deleted_at", @db.Text("later"))], [
    @db.Predicate::Eq("id", @db.Integer(1L)),
    @db.Predicate::IsNull("deleted_at"),
  ]) catch {
    _ => fail("update")
  }
  assert_eq(second, 0L)
}

///|
test "delete_where removes the matching rows and refuses an empty list" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)",
  ) catch {
    _ => fail("create")
  }
  conn.exec("INSERT INTO users VALUES (1, 'ada', 36), (2, 'alan', 41)") catch {
    _ => fail("seed")
  }
  let users = user_table() catch { _ => fail("table") }
  let removed = users.delete_where(conn, [
    @db.Predicate::Eq("id", @db.Integer(1L)),
  ]) catch {
    _ => fail("delete")
  }
  assert_eq(removed, 1L)
  assert_eq(users.count(conn) catch { _ => fail("count") }, 1L)
  let survivor = users.find(conn, @db.Integer(2L)) catch { _ => fail("find") }
  match survivor {
    Some(_) => ()
    None => fail("the other row was removed")
  }
  let refused = try {
    ignore(users.delete_where(conn, []))
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
  assert_eq(users.count(conn) catch { _ => fail("count2") }, 1L)
}

///|
test "a predicate with an illegal column name is refused before it runs" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)") catch {
    _ => fail("create")
  }
  conn.exec("INSERT INTO users VALUES (1, 'ada')") catch {
    _ => fail("seed")
  }
  let users = user_table() catch { _ => fail("table") }
  let refused = try {
    ignore(
      users.delete_where(conn, [@db.Predicate::Eq("a;drop", @db.Integer(1L))]),
    )
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
  assert_eq(users.count(conn) catch { _ => fail("count") }, 1L)
}

///|
fn assert_ignored_insert(name : String) -> Unit raise {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT IGNORE, age INTEGER DEFAULT 0); " +
    "CREATE TRIGGER skip_name BEFORE INSERT ON users WHEN NEW.name = 'skip' BEGIN SELECT RAISE(IGNORE); END",
  )
  let users = user_table()
  assert_eq(users.insert(conn, [("name", @db.Text("Ada"))]), 1L)
  assert_eq(users.insert(conn, [("name", @db.Text("Bea"))]), 2L)
  let result = Some(users.insert(conn, [("name", @db.Text(name))])) catch {
    @db.DbError::Step(_) => None
    error => raise error
  }
  assert_eq(result, None)
  assert_eq(conn.changes(), 0L)
  assert_eq(conn.last_insert_rowid(), 2L)
  assert_eq(users.count(conn), 2L)
  // A real insert can reuse the previous id, even on the same connection.
  assert_eq(users.delete(conn, @db.Integer(2L)), 1L)
  assert_eq(users.insert(conn, [("name", @db.Text("Cy"))]), 2L)
}

///|
test "insert refuses a stale rowid after schema ON CONFLICT IGNORE" {
  assert_ignored_insert("Ada")
}

///|
test "insert refuses a stale rowid after a BEFORE trigger skips the write" {
  assert_ignored_insert("skip")
}
