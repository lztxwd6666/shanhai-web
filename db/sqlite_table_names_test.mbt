///|
fn literal_table() -> @db.Table[String] raise @db.DbError {
  let schema = @db.TableSchema::new(
    name="main.labels",
    id_column="CuRrEnT_dAtE",
    columns=["CuRrEnT_dAtE", "null", "note"],
    decode=row => @db.row_text(row, "null"),
  )
  @db.Table::from_schema(schema)
}

///|
test "SQLite typed reads and grouped filters resolve literal-like column names" {
  let c = @db.Conn::memory()
  defer c.close()
  c.exec(
    "CREATE TABLE labels([CuRrEnT_dAtE] TEXT PRIMARY KEY, [null] TEXT, note TEXT); " +
    "INSERT INTO labels VALUES ('z', 'last', 'keep'), ('a', 'first', 'keep')",
  )
  let t = literal_table()
  assert_eq(t.find(c, @db.Text("z")), Some("last"))
  assert_eq(t.list(c, limit=1), ["first"])
  let pick = @db.Filter::any([
    @db.Filter::pred(Eq("labels.null", @db.Text("first"))),
    @db.Filter::pred(Eq("CuRrEnT_dAtE", @db.Text("no-row"))),
  ])
  assert_eq(t.list_filter(c, pick), ["first"])
  assert_eq(t.count_filter(c, pick), 1L)
  assert_true(t.exists_filter(c, pick))
  assert_eq(t.count_where(c, [IsNull("null")]), 0L)
  assert_false(t.exists_where(c, [IsNull("null")]))
  t.columns[1] = "missing"
  let outcome = Ok(t.find(c, @db.Text("a"))) catch { e => Err(e) }
  assert_true(outcome is Err(@db.DbError::Prepare(_)))
}

///|
test "SQLite typed write guards never compare SQL NULL or the clock instead of a column" {
  let c = @db.Conn::memory()
  defer c.close()
  c.exec(
    "CREATE TABLE labels([CuRrEnT_dAtE] TEXT PRIMARY KEY, [null] TEXT, note TEXT); " +
    "INSERT INTO labels VALUES ('not-today', 'other', 'untouched'), (CURRENT_DATE, 'today', 'old')",
  )
  let t = literal_table()
  let clock = c.prepare("SELECT CURRENT_DATE AS day")
  defer clock.finalize()
  let day = clock.first([]).unwrap().get("day").unwrap()
  assert_eq(t.update(c, day, [("note", @db.Text("new"))]), 1L)
  let nobody = @db.Filter::all([@db.Filter::pred(IsNull("null"))])
  assert_eq(t.update_filter(c, [("note", @db.Text("wrong"))], nobody), 0L)
  assert_eq(t.delete_filter(c, nobody), 0L)
  assert_eq(t.delete_where(c, [IsNull("null")]), 0L)
  let read = c.prepare("SELECT note FROM labels ORDER BY [null]")
  defer read.finalize()
  assert_eq(read.all([]).map(r => @db.row_text(r, "note")), [
    Some("untouched"),
    Some("new"),
  ])
}

///|
test "SQLite typed RETURNING, batches and conflict targets use stored data" {
  let c = @db.Conn::memory()
  defer c.close()
  c.exec(
    "CREATE TABLE labels([CuRrEnT_dAtE] INTEGER PRIMARY KEY, [null] TEXT, note TEXT)",
  )
  let t = literal_table()
  let first = [("CuRrEnT_dAtE", @db.Integer(1L)), ("null", @db.Text("one"))]
  assert_eq(t.insert_get_atomic(c, first), "one")
  let next = [("CuRrEnT_dAtE", @db.Integer(2L)), ("null", @db.Text("two"))]
  assert_eq(t.insert_many_strict(c, [next]), 1L)
  assert_eq(t.update_many(c, [(2L, [("null", @db.Text("second"))])]), 1L)
  assert_eq(
    t.upsert(
      c,
      [("CuRrEnT_dAtE", @db.Integer(1L)), ("null", @db.Text("up"))],
      action=UpdateColumns(["null"]),
    ),
    1L,
  )
  assert_eq(t.find(c, @db.Integer(1L)), Some("up"))
  assert_eq(
    t.update_get(c, @db.Integer(1L), [("null", @db.Text("changed"))]),
    Some("changed"),
  )
  assert_eq(t.delete_get(c, @db.Integer(2L)), Some("second"))
  assert_eq(t.list(c), ["changed"])
}

///|
test "SQLite typed two-column keys and keyword table names work without changing shared builder SQL" {
  let c = @db.Conn::memory()
  defer c.close()
  c.exec(
    "CREATE TABLE [order]([current_date] INT, [current_time] INT, [select] TEXT, PRIMARY KEY([current_date],[current_time]))",
  )
  let t = @db.Int64PairTable::new(
    name="main.order",
    first_key="current_date",
    second_key="current_time",
    columns=["current_date", "current_time", "select"],
    decode=r => @db.row_text(r, "select"),
  )
  assert_eq(t.insert(c, (1L, 2L), [("select", @db.Text("a"))]), 1L)
  assert_eq(t.insert(c, (1L, 3L), [("select", @db.Text("b"))]), 1L)
  assert_eq(t.find(c, (1L, 2L)), Some("a"))
  assert_eq(t.update(c, (1L, 3L), [("select", @db.Text("new"))]), 1L)
  assert_eq(t.delete(c, (1L, 2L)), 1L)
  assert_eq(t.find(c, (1L, 3L)), Some("new"))
  let q = @db.Select::new("items")
    .columns(["current_date"])
    .where_eq("id", @db.Integer(1L))
  assert_eq(
    q.to_sql(style=Question).text,
    "SELECT current_date FROM items WHERE id = ?",
  )
  assert_eq(
    q.to_sql(style=Dollar).text,
    "SELECT current_date FROM items WHERE id = $1",
  )
}
