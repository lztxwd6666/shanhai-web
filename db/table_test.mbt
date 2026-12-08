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
