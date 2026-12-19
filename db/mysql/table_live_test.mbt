///|
#derive(Eq, Debug)
priv struct CatalogItem {
  id : Int64
  name : String
  note : String?
  payload : Bytes?
  amount : Double
}

///|
fn decode_catalog_item(row : @db.Row) -> CatalogItem? {
  let id = match row.get("id") {
    Some(@db.Integer(value)) => value
    _ => return None
  }
  let name = match row.get("name") {
    Some(@db.Text(value)) => value
    _ => return None
  }
  let note = match row.get("note") {
    Some(@db.Null) => None
    Some(@db.Text(value)) => Some(value)
    _ => return None
  }
  let payload = match row.get("payload") {
    Some(@db.Null) => None
    Some(@db.Blob(value)) => Some(value)
    _ => return None
  }
  let amount = match row.get("amount") {
    Some(@db.Real(value)) => value
    _ => return None
  }
  Some({ id, name, note, payload, amount, })
}

///|
fn empty_catalog_item(_row : @db.Row) -> CatalogItem? {
  None
}

///|
fn catalog_table() -> Table[CatalogItem] raise MysqlError {
  let int : ColumnType = Int
  let text : ColumnType = Text
  let real : ColumnType = Real
  let bytes : ColumnType = Bytes
  Table::new(
    name="shanhai_typed_table",
    id_column="id",
    columns=["id", "name", "note", "payload", "amount"],
    types=Map([
      ("id", int),
      ("name", text),
      ("note", text),
      ("payload", bytes),
      ("amount", real),
    ]),
    decode=decode_catalog_item,
  )
}

///|
fn create_catalog_table(conn : Conn) -> Unit raise MysqlError {
  ignore(conn.execute("DROP TEMPORARY TABLE IF EXISTS shanhai_typed_table", []))
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_typed_table (id BIGINT PRIMARY KEY AUTO_INCREMENT, name VARCHAR(255) NOT NULL DEFAULT 'anon', note VARCHAR(255) NULL, payload LONGBLOB NULL, amount DOUBLE NOT NULL DEFAULT 0) ENGINE=InnoDB",
      [],
    ),
  )
}

///|
test "mysql typed table CRUD preserves values and rejects unsafe input" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  create_catalog_table(conn)
  let table = catalog_table() catch { _ => fail("table") }
  let default_row = table.insert_get(conn, []) catch {
    _ => fail("default insert")
  }
  assert_eq(default_row.id, 1L)
  assert_eq(default_row.name, "anon")
  assert_eq(default_row.note, None)
  assert_eq(default_row.payload, None)
  assert_eq(default_row.amount, 0.0)
  let injection = "x' OR 1=1 -- 🌿\r\n\\"
  let second = table.insert_get(conn, [
    ("name", @db.Text(injection)),
    ("note", @db.Text("")),
    ("payload", @db.Blob(b"")),
    ("amount", @db.Real(1.5)),
  ]) catch {
    _ => fail("insert")
  }
  assert_eq(second.id, 2L)
  assert_eq(second.name, injection)
  assert_eq(second.note, Some(""))
  assert_eq(second.payload, Some(b""))
  assert_eq(second.amount, 1.5)
  let binary = b"\x00\xffA"
  let third = table.insert_get(conn, [
    ("name", @db.Text("oak")),
    ("note", @db.Null),
    ("payload", @db.Blob(binary)),
    ("amount", @db.Real(0.0)),
  ]) catch {
    _ => fail("insert binary")
  }
  assert_eq(table.find(conn, @db.Integer(3L)), Some(third))
  assert_eq(table.find(conn, @db.Integer(999L)), None)
  assert_eq(table.count(conn), 3L)
  assert_true(
    table.exists_where(conn, [@db.Predicate::Eq("name", @db.Text(injection))]),
  )
  assert_false(
    table.exists_where(conn, [
      @db.Predicate::Like("name", @db.Text("no-such-pattern%")),
    ]),
  )
  let large = Bytes::from_array(
    FixedArray::make(70_000, b'\xff').mapi((i, _) => (i % 251).to_byte()),
  )
  let fourth = table.insert(conn, [
    ("name", @db.Text("large")),
    ("payload", @db.Blob(large)),
    ("amount", @db.Real(4.0)),
  ]) catch {
    _ => fail("insert large")
  }
  assert_eq(fourth, 4L)
  match table.find(conn, @db.Integer(4L)) {
    Some(row) => assert_eq(row.payload, Some(large))
    None => fail("large row missing")
  }
  let listed = table.list(conn, limit=2, offset=1)
  assert_eq(listed.map(row => row.id), [2L, 3L])
  let filtered = table.list_where(conn, [
    @db.Predicate::Ge("id", @db.Integer(3L)),
  ])
  assert_eq(filtered.map(row => row.id), [3L, 4L])
  assert_eq(
    table.count_where(conn, [@db.Predicate::Ge("id", @db.Integer(3L))]),
    2L,
  )
  assert_eq(
    table.update(conn, @db.Integer(2L), [("name", @db.Text("updated"))]),
    1L,
  )
  assert_eq(
    table.update(conn, @db.Integer(999L), [("name", @db.Text("none"))]),
    0L,
  )
  assert_eq(
    table.update_where(conn, [("note", @db.Null)], [
      @db.Predicate::Eq("id", @db.Integer(2L)),
    ]),
    1L,
  )
  assert_eq(table.find(conn, @db.Integer(2L)).map(row => row.note), Some(None))
  let rejected = try {
    ignore(table.update_where(conn, [("name", @db.Text("x"))], []))
    false
  } catch {
    MysqlError::Query(_) => true
    _ => false
  }
  assert_true(rejected)
  let inserted = table.insert_many(conn, [
    [("name", @db.Text("batch-a")), ("amount", @db.Real(1.0))],
    [("name", @db.Text("batch-b")), ("amount", @db.Real(2.0))],
  ])
  assert_eq(inserted, 2L)
  let before = table.count(conn)
  let failed_batch = try {
    ignore(
      table.insert_many_strict(conn, [
        [("name", @db.Text("rollback-a")), ("amount", @db.Real(1.0))],
        [("id", @db.Integer(1L)), ("name", @db.Text("duplicate"))],
      ]),
    )
    false
  } catch {
    MysqlError::Query(_) => true
    _ => false
  }
  assert_true(failed_batch)
  assert_eq(table.count(conn), before)
  let updated = table.update_many(conn, [
    (2L, [("name", @db.Text("many-2"))]),
    (3L, [("name", @db.Text("many-3"))]),
  ])
  assert_eq(updated, 2L)
  let failed_update = try {
    ignore(
      table.update_many(conn, [
        (2L, [("name", @db.Text("rollback"))]),
        (999L, [("name", @db.Text("missing"))]),
      ]),
    )
    false
  } catch {
    MysqlError::Query(_) => true
    _ => false
  }
  assert_true(failed_update)
  assert_eq(
    table.find(conn, @db.Integer(2L)).map(row => row.name),
    Some("many-2"),
  )
  // MySQL reports changed rows: assigning the same value returns zero.
  assert_eq(
    table.update(conn, @db.Integer(2L), [("name", @db.Text("many-2"))]),
    0L,
  )
  ignore(
    table.upsert(
      conn,
      [
        ("id", @db.Integer(2L)),
        ("name", @db.Text("upserted")),
        ("note", @db.Text("ignored-existing")),
        ("payload", @db.Blob(b"new")),
        ("amount", @db.Real(9.0)),
      ],
      action=@db.UpdateColumns(["name", "amount"]),
    ),
  )
  match table.find(conn, @db.Integer(2L)) {
    Some(row) => {
      assert_eq(row.name, "upserted")
      assert_eq(row.amount, 9.0)
      assert_eq(row.note, None)
      assert_eq(row.payload, Some(b""))
    }
    None => fail("upsert row missing")
  }
  ignore(
    table.upsert(
      conn,
      [
        ("id", @db.Integer(2L)),
        ("name", @db.Text("do-nothing")),
        ("amount", @db.Real(1.0)),
      ],
      action=@db.DoNothing,
    ),
  )
  assert_eq(
    table.find(conn, @db.Integer(2L)).map(row => row.name),
    Some("upserted"),
  )
  assert_eq(table.delete(conn, @db.Integer(1L)), 1L)
  assert_eq(table.find(conn, @db.Integer(1L)), None)
  let deleted = table.delete_where(conn, [
    @db.Predicate::Ge("id", @db.Integer(2L)),
  ])
  assert_true(deleted >= 1L)
  assert_false(table.exists_where(conn, []))
}

///|
test "mysql typed bindings and binary rows distinguish null, empty and invalid bytes" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  let payload = @utf8.encode("a'b\\c? -- 🌿")
  let rows = conn.query_bytes_values("SELECT ?, ?, ?", [
    @db.Text("a'b\\c? -- 🌿"),
    @db.Blob(b"\x00\xffA"),
    @db.Null,
  ]) catch {
    _ => fail("bind")
  }
  assert_eq(rows, [[Some(payload), Some(b"\x00\xffA"), None]])
  let empty = conn.query_bytes_values("SELECT ?, ?", [
    @db.Text(""),
    @db.Blob(b""),
  ])
  assert_eq(empty, [[Some(b""), Some(b"")]])
  let mismatch = try {
    ignore(conn.interpolate_values("SELECT ? ?", [@db.Integer(1L)]))
    false
  } catch {
    MysqlError::Query(_) => true
    _ => false
  }
  assert_true(mismatch)
  let nonfinite = try {
    ignore(conn.interpolate_values("SELECT ?", [@db.Real(1.0 / 0.0)]))
    false
  } catch {
    MysqlError::Encode(_) => true
    _ => false
  }
  assert_true(nonfinite)
  let typed = conn.query_rows_typed(
    "SELECT UNHEX(?), NULL, ?, ?",
    [@db.Text("00ff41"), @db.Blob(b""), @db.Text("12")],
    ["bin", "null", "empty", "num"],
    [Bytes, Bytes, Bytes, Int],
  )
  assert_eq(typed.length(), 1)
  assert_eq(typed[0].get("bin"), Some(@db.Blob(b"\x00\xffA")))
  assert_eq(typed[0].get("null"), Some(@db.Null))
  assert_eq(typed[0].get("empty"), Some(@db.Blob(b"")))
  assert_eq(typed[0].get("num"), Some(@db.Integer(12L)))
  let bad_text = try {
    ignore(
      conn.query_rows_typed("SELECT ?", [@db.Blob(b"\xff")], ["bad"], [Text]),
    )
    false
  } catch {
    MysqlError::Decode(column=0) => true
    _ => false
  }
  assert_true(bad_text)
  let invalid_table = try {
    ignore(
      Table::new(
        name="users; DROP TABLE users",
        id_column="id",
        columns=["id"],
        decode=empty_catalog_item,
      ),
    )
    false
  } catch {
    MysqlError::Query(_) => true
    _ => false
  }
  assert_true(invalid_table)
}

///|
test "mysql table consumes the shared TableSchema descriptor" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  create_catalog_table(conn)
  let schema = @db.TableSchema::new(
    name="shanhai_typed_table",
    id_column="id",
    columns=["id", "name", "note", "payload", "amount"],
    decode=row => {
      let id = match row.get("id") {
        Some(value) => value.as_int()
        None => None
      }
      let name = match row.get("name") {
        Some(value) => value.as_text()
        None => None
      }
      let amount = match row.get("amount") {
        Some(value) => value.as_double()
        None => None
      }
      match (id, name, amount) {
        (Some(id), Some(name), Some(amount)) =>
          Some({ id, name, note: None, payload: None, amount, })
        _ => None
      }
    },
  ) catch {
    _ => fail("schema")
  }
  let table = Table::from_schema(schema)
  let inserted = table.insert(conn, [
    ("name", @db.Text("shared")),
    ("amount", @db.Real(3.5)),
  ])
  assert_eq(inserted, 1L)
  match table.find(conn, @db.Integer(1L)) {
    Some(row) => {
      assert_eq(row.name, "shared")
      assert_eq(row.amount, 3.5)
    }
    None => fail("shared schema row missing")
  }
}
