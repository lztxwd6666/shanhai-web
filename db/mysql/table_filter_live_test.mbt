///|
#derive(Eq, Debug)
priv struct FilterMember {
  id : Int64
  name : String
  tenant : Int64
  note : String?
}

///|
fn decode_filter_member(row : @db.Row) -> FilterMember? {
  let id = match row.get("id") {
    Some(@db.Integer(value)) => value
    _ => return None
  }
  let name = match row.get("name") {
    Some(@db.Text(value)) => value
    _ => return None
  }
  let tenant = match row.get("tenant") {
    Some(@db.Integer(value)) => value
    _ => return None
  }
  let note = match row.get("note") {
    Some(@db.Null) => None
    Some(@db.Text(value)) => Some(value)
    _ => return None
  }
  Some({ id, name, tenant, note, })
}

///|
fn filter_member_table() -> Table[FilterMember] raise MysqlError {
  let int : ColumnType = Int
  let text : ColumnType = Text
  Table::new(
    name="shanhai_filter_members",
    id_column="id",
    columns=["id", "name", "tenant", "note"],
    types=Map([("id", int), ("name", text), ("tenant", int), ("note", text)]),
    decode=decode_filter_member,
  )
}

///|
fn create_filter_members(conn : Conn) -> Unit raise MysqlError {
  ignore(
    conn.execute("DROP TEMPORARY TABLE IF EXISTS shanhai_filter_members", []),
  )
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_filter_members (id BIGINT PRIMARY KEY, name VARCHAR(255) NOT NULL, tenant BIGINT NOT NULL, note VARCHAR(255) NULL) ENGINE=InnoDB",
      [],
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO shanhai_filter_members VALUES (1, 'Else', 7, 'gamma'), (2, 'Ben', 7, NULL), (4, 'Ada', 8, NULL), (6, 'Ada', 7, 'beta'), (8, 'Ada', 7, 'alpha')",
      [],
    ),
  )
}

///|
fn filter_member_page(rows : Array[FilterMember]) -> Array[Int64] {
  rows.map(row => row.id)
}

///|
test "mysql filters apply nested groups, NULL and IN to paging and counts" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  create_filter_members(conn)
  let members = filter_member_table() catch { _ => fail("table") }
  let filter = @db.Filter::all([
    @db.Filter::pred(@db.Eq("tenant", @db.Integer(7L))),
    @db.Filter::any([
      @db.Filter::pred(
        @db.In("id", [@db.Integer(2L), @db.Integer(6L), @db.Integer(9L)]),
      ),
      @db.Filter::negate(@db.Filter::pred(@db.IsNull("note"))),
    ]),
    @db.Filter::negate(@db.Filter::pred(@db.Eq("name", @db.Text("Ben")))),
  ])
  assert_eq(members.count_filter(conn, filter), 3L)
  assert_eq(filter_member_page(members.list_filter(conn, filter)), [1L, 6L, 8L])
  assert_eq(
    filter_member_page(members.list_filter(conn, filter, limit=1, offset=1)),
    [6L],
  )
  assert_eq(members.list_filter(conn, filter, limit=0), [])
  assert_eq(
    filter_member_page(members.list_filter(conn, filter, limit=10, offset=100)),
    [],
  )
  assert_eq(
    members.count_filter(conn, @db.Filter::pred(@db.IsNull("note"))),
    2L,
  )
  assert_eq(
    members.count_filter(conn, @db.Filter::pred(@db.IsNotNull("note"))),
    3L,
  )
  // Repeated children are allowed and keep their parameter order.
  let twice = @db.Filter::all([
    @db.Filter::pred(@db.Eq("id", @db.Integer(6L))),
    @db.Filter::pred(@db.Eq("id", @db.Integer(6L))),
  ])
  assert_eq(members.count_filter(conn, twice), 1L)
}

///|
test "mysql filter writes count changed rows and guard empty or invalid expressions" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  create_filter_members(conn)
  let members = filter_member_table() catch { _ => fail("table") }
  let active = @db.Filter::pred(@db.IsNotNull("note"))
  assert_eq(
    members.update_filter(conn, [("name", @db.Text("O'Brien"))], active),
    3,
  )
  assert_eq(
    members.count_where(conn, [@db.Eq("name", @db.Text("O'Brien"))]),
    3L,
  )
  // MySQL reports changed rows: assigning the same values changes nothing.
  assert_eq(
    members.update_filter(conn, [("name", @db.Text("O'Brien"))], active),
    0,
  )
  assert_eq(members.list_filter(conn, active, limit=2).map(row => row.name), [
    "O'Brien", "O'Brien",
  ])
  // A malicious value stays a bound parameter.
  let hostile = @db.Filter::pred(
    @db.Eq("name", @db.Text("x' OR 1=1 -- \\ 🌿")),
  )
  assert_eq(members.count_filter(conn, hostile), 0L)
  assert_eq(filter_member_page(members.list_filter(conn, hostile)), [])
  let mut deep = @db.Filter::pred(@db.IsNull("note"))
  for _ in 0..<33 {
    deep = @db.Filter::negate(deep)
  }
  let mut wide = @db.Filter::pred(@db.IsNull("note"))
  for _ in 0..<12 {
    wide = @db.Filter::any([wide, wide])
  }
  let hostile_column = @db.Filter::pred(
    @db.IsNull("note; DROP TABLE shanhai_filter_members"),
  )
  let bad_filters : Array[@db.Filter] = [
    @db.Filter::all([]),
    @db.Filter::any([]),
    @db.Filter::negate(@db.Filter::all([])),
    @db.Filter::any([active, @db.Filter::pred(@db.In("id", []))]),
    @db.Filter::all([@db.Filter::pred(@db.IsNull("bad name"))]),
    hostile_column,
    deep,
    wide,
  ]
  for bad in bad_filters {
    for op in 0..<4 {
      let rejected = try {
        match op {
          0 => ignore(members.list_filter(conn, bad))
          1 => ignore(members.count_filter(conn, bad))
          2 =>
            ignore(members.update_filter(conn, [("name", @db.Text("x"))], bad))
          _ => ignore(members.delete_filter(conn, bad))
        }
        false
      } catch {
        MysqlError::Query(_) => true
        _ => false
      }
      assert_true(rejected, msg="operation \{op}")
    }
    // Every rejected statement leaves the connection usable.
    assert_eq(members.count(conn), 5L)
  }
  for
    (values, label) in [
      ([("secret", @db.Text("x"))], "undeclared"),
      ([("name", @db.Text("a")), ("name", @db.Text("b"))], "duplicate"),
      ([], "empty"),
    ] {
    let rejected = try {
      ignore(members.update_filter(conn, values, active))
      false
    } catch {
      MysqlError::Query(_) => true
      _ => false
    }
    assert_true(rejected, msg=label)
  }
  for op in 0..<3 {
    let rejected = try {
      match op {
        0 => ignore(members.list_filter(conn, active, limit=-1))
        1 => ignore(members.list_filter(conn, active, offset=1))
        _ => ignore(members.list_filter(conn, active, limit=1, offset=-1))
      }
      false
    } catch {
      MysqlError::Query(_) => true
      _ => false
    }
    assert_true(rejected)
  }
  assert_eq(members.count_filter(conn, active), 3L)
  assert_eq(members.delete_filter(conn, active), 3)
  assert_eq(members.delete_filter(conn, active), 0)
  assert_eq(filter_member_page(members.list(conn)), [2L, 4L])
}
