///|
/// Typed-table integration tests against a real PostgreSQL server.

///|
struct PgUser {
  id : Int64
  name : String
}

///|
fn decode_pg_user(row : @db.Row) -> PgUser? {
  let id = @db.row_int(row, "id")
  let name = @db.row_text(row, "name")
  match (id, name) {
    (Some(id), Some(name)) => Some({ id, name, })
    _ => None
  }
}

///|
async test "PgTable CRUD round trips through the extended protocol" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_pg_users (id serial PRIMARY KEY, name text NOT NULL)",
    ) catch {
      _ => fail("create")
    },
  )
  let users = PgTable::new(
    name="shanhai_pg_users",
    id_column="id",
    columns=["id", "name"],
    decode=decode_pg_user,
  ) catch {
    _ => fail("table")
  }
  let id = users.insert(conn, [("name", @db.Text("ada"))]) catch {
    _ => fail("insert")
  }
  assert_eq(id, 1L)
  let found = users.find(conn, @db.Integer(id)) catch { _ => fail("find") }
  match found {
    Some(u) => {
      assert_eq(u.id, 1L)
      assert_eq(u.name, "ada")
    }
    None => fail("not found")
  }
  assert_eq(users.count(conn) catch { _ => fail("count") }, 1L)
  let listed = users.list(conn) catch { _ => fail("list") }
  assert_eq(listed.length(), 1)
  let changed = users.update(conn, @db.Integer(id), [("name", @db.Text("alan"))]) catch {
    _ => fail("update")
  }
  assert_eq(changed, 1)
  let removed = users.delete(conn, @db.Integer(id)) catch {
    _ => fail("delete")
  }
  assert_eq(removed, 1)
  assert_eq(users.count(conn) catch { _ => fail("count2") }, 0L)
}
