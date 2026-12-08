///|
/// Coverage-oriented behaviour tests for the public data-layer surface.
///
/// These are not line-count fillers: each assertion pins a documented
/// conversion, error message, or builder edge.

///|
test "value accessors cover every carrier" {
  assert_eq(@db.Value::type_name(@db.Null), "null")
  assert_eq(@db.Value::type_name(@db.Integer(1L)), "integer")
  assert_eq(@db.Value::type_name(@db.Real(1.0)), "real")
  assert_eq(@db.Value::type_name(@db.Text("x")), "text")
  assert_eq(@db.Value::type_name(@db.Blob(b"x")), "blob")
  assert_eq(@db.Integer(3L).as_double(), Some(3.0))
  assert_eq(@db.Integer(3L).as_text(), Some("3"))
  assert_eq(@db.Real(1.5).as_text(), Some("1.5"))
  assert_eq(@db.Text("9").as_double(), Some(9.0))
  assert_eq(@db.Blob(b"xy").as_text(), None)
  assert_eq(@db.Text("hi").as_blob(), Some(b"hi"))
  assert_eq(@db.Integer(4L).as_blob(), None)
  assert_eq(@db.Text("{\"a\":1}").as_json() is Some(_), true)
  assert_eq(@db.Text("{").as_json(), None)
  assert_eq(@db.Integer(2L).as_json() is Some(_), true)
}

///|
test "row views are consistent" {
  let row = @db.Row::new(["a", "b"], [@db.Integer(1L), @db.Text("x")])
  assert_eq(row.names(), ["a", "b"])
  assert_eq(row.values(), [@db.Integer(1L), @db.Text("x")])
  assert_eq(row.at(-1), None)
  assert_eq(row.at(9), None)
  let map = row.to_map()
  assert_eq(map.get("b"), Some(@db.Text("x")))
  let rebuilt = @db.Row::from_map(map)
  assert_eq(rebuilt.length(), 2)
}

///|
test "column kinds and error text" {
  assert_eq(@db.ColumnKind::of(1), @db.Int)
  assert_eq(@db.ColumnKind::of(2), @db.Float)
  assert_eq(@db.ColumnKind::of(3), @db.Str)
  assert_eq(@db.ColumnKind::of(4), @db.Bytes)
  assert_eq(@db.ColumnKind::of(9), @db.NullKind)
  assert_eq(@db.DbError::Unavailable.to_string(), "sqlite unavailable")
  assert_eq(@db.DbError::Open("x").to_string(), "open: x")
  assert_eq(@db.DbError::Prepare("x").to_string(), "prepare: x")
  assert_eq(@db.DbError::Step("x").to_string(), "step: x")
  assert_eq(@db.DbError::Bind("x").to_string(), "bind: x")
  assert_eq(@db.DbError::Decode("x").to_string(), "decode: x")
  assert_eq(@db.DbError::Invalid("x").to_string(), "invalid: x")
}

///|
test "pool counters and error paths" {
  let pool = @db.Pool::new(path=":memory:", max_size=1)
  assert_eq(pool.live_count(), 0)
  assert_eq(pool.idle_count(), 0)
  assert_false(pool.is_closed())
  let conn = pool.acquire() catch { _ => fail("acquire") }
  assert_eq(pool.live_count(), 1)
  let failed = try {
    pool.run(fn(_c) -> Unit raise { raise @db.DbError::Step("boom") })
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  // The error path released the connection.
  assert_eq(pool.live_count(), 1)
  pool.release(conn)
  assert_eq(pool.idle_count(), 1)
  pool.close()
  assert_true(pool.is_closed())
}

///|
test "conn helpers and closed guards" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  conn.exec("CREATE TABLE t (a INTEGER)") catch {
    _ => fail("create")
  }
  let ins = conn.prepare("INSERT INTO t VALUES (?)") catch { _ => fail("prep") }
  assert_eq(ins.parameter_count(), 1)
  ins.execute([@db.Integer(1L)]) catch {
    _ => fail("insert")
  }
  assert_eq(conn.changes(), 1L)
  assert_eq(conn.last_insert_rowid(), 1L)
  ins.finalize()
  let prepared = try {
    ignore(conn.prepare("SELECT 1"))
    true
  } catch {
    _ => false
  }
  assert_true(prepared)
  conn.close()
}

///|
test "builders cover the operators" {
  let sql = @db.Select::new("t")
    .where_ne("a", @db.Integer(1L))
    .where_gt("b", @db.Integer(2L))
    .where_ge("c", @db.Integer(3L))
    .where_lt("d", @db.Integer(4L))
    .where_le("e", @db.Integer(5L))
    .where_null("f")
    .where_not_null("g")
    .order_by("a", @db.Asc)
    .to_sql() catch {
      _ => fail("render")
    }
  assert_true(sql.text.contains("IS NULL"))
  assert_true(sql.text.contains("IS NOT NULL"))
  assert_true(sql.text.contains("ORDER BY a ASC"))
  let insert_bad = try {
    ignore(
      @db.Insert::new("t")
      .set(["a"], [@db.Integer(1L)])
      .row([@db.Integer(1L), @db.Integer(2L)])
      .to_sql(),
    )
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(insert_bad)
  let update_bad = try {
    ignore(@db.Update::new("t").to_sql())
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(update_bad)
  let delete = @db.Delete::new("t").where_eq("id", @db.Integer(1L)).to_sql() catch {
      _ => fail("delete")
    }
  assert_eq(delete.text, "DELETE FROM t WHERE id = ?")
}

///|
struct ListedRow {
  id : Int64
  name : String
}

///|
test "table list bounds and missing rows" {
  let conn = @db.Conn::memory() catch { _ => fail("open") }
  defer conn.close()
  conn.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)") catch {
    _ => fail("create")
  }
  conn.exec("INSERT INTO t (name) VALUES ('a'), ('b'), ('c')") catch {
    _ => fail("insert")
  }
  let table = @db.Table::new(name="t", id_column="id", columns=["id", "name"], decode=fn(
    row,
  ) {
    match (@db.row_int(row, "id"), @db.row_text(row, "name")) {
      (Some(id), Some(name)) => Some({ id, name, })
      _ => None
    }
  }) catch {
    _ => fail("table")
  }
  let page = table.list(conn, limit=1, offset=1) catch { _ => fail("list") }
  assert_eq(page.length(), 1)
  assert_eq(page[0].id, 2L)
  assert_eq(page[0].name, "b")
  let missing = table.find(conn, @db.Integer(99L)) catch { _ => fail("find") }
  assert_true(missing is None)
  let no_col = try {
    ignore(table.insert(conn, [("nope", @db.Integer(1L))]))
    "inserted"
  } catch {
    @db.DbError::Step(_) => "step error"
    e => e.to_string()
  }
  // A bogus column reaches SQLite and fails there; the point is that the
  // engine rejects it rather than the driver silently ignoring the column.
  assert_true(no_col != "inserted")
}
