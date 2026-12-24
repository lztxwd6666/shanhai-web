///|
fn label_table() -> @db.Table[Array[String]] raise @db.DbError {
  @db.Table::new(
    name="t",
    id_column="id",
    columns=["id", "abc", "current_date"],
    decode=row => Some(row.names()),
  )
}

///|
test "SQLite generated projection labels retain SQLite naming modes and schema case" {
  let c = @db.Conn::memory()
  defer c.close()
  c.exec(
    "CREATE TABLE t(id INTEGER PRIMARY KEY, AbC TEXT, [CuRrEnT_dAtE] TEXT)",
  )
  let t = label_table()
  let qualified = label_table()
  qualified.columns[1] = "t.abc"
  for
    (pragmas, names, qualified_names) in [
      (
        "PRAGMA short_column_names=ON; PRAGMA full_column_names=OFF",
        ["id", "AbC", "CuRrEnT_dAtE"],
        ["id", "AbC", "CuRrEnT_dAtE"],
      ),
      (
        "PRAGMA short_column_names=OFF; PRAGMA full_column_names=OFF",
        ["id", "abc", "current_date"],
        ["id", "t.abc", "current_date"],
      ),
      (
        "PRAGMA short_column_names=ON; PRAGMA full_column_names=ON",
        ["t.id", "t.AbC", "t.CuRrEnT_dAtE"],
        ["t.id", "t.AbC", "t.CuRrEnT_dAtE"],
      ),
      (
        "PRAGMA short_column_names=OFF; PRAGMA full_column_names=ON",
        ["t.id", "t.AbC", "t.CuRrEnT_dAtE"],
        ["t.id", "t.AbC", "t.CuRrEnT_dAtE"],
      ),
    ] {
    c.exec(pragmas)
    assert_eq(t.insert_get(c, []), names)
    assert_eq(t.find(c, @db.Integer(1L)), Some(names))
    assert_eq(qualified.find(c, @db.Integer(1L)), Some(qualified_names))
    assert_eq(t.list(c), [names])
    assert_eq(
      t.update_get(c, @db.Integer(1L), [("abc", @db.Text("updated"))]),
      Some(names),
    )
    assert_eq(t.delete_get(c, @db.Integer(1L)), Some(names))
    assert_eq(t.insert_get_atomic(c, []), names)
    assert_eq(t.delete(c, @db.Integer(1L)), 1L)
  }
}

///|
test "SQLite generated projection labels are read by name while raw and wildcard labels remain verbatim" {
  let c = @db.Conn::memory()
  defer c.close()
  c.exec(
    "PRAGMA short_column_names=OFF; PRAGMA full_column_names=OFF; CREATE TABLE t(id INTEGER PRIMARY KEY, abc TEXT, [current_date] TEXT, \"[abc]\" TEXT); INSERT INTO t VALUES (1, 'keep', 'stored', 'wildcard')",
  )
  let ordinary = @db.Table::new(
    name="t",
    id_column="id",
    columns=["id", "abc", "current_date"],
    decode=row => @db.row_text(row, "abc"),
  )
  let wildcard = @db.Table::new(name="t", id_column="id", columns=[], decode=row => {
    @db.row_text(row, "[abc]")
  })
  assert_eq(ordinary.find(c, @db.Integer(1L)), Some("keep"))
  assert_eq(wildcard.find(c, @db.Integer(1L)), Some("wildcard"))
  let raw = c.prepare("SELECT [abc] FROM t")
  defer raw.finalize()
  assert_eq(raw.first([]).unwrap().names(), ["[abc]"])
}

///|
test "SQLite projection label repair uses the emitted projection despite validator and decoder changes" {
  let c = @db.Conn::memory()
  defer c.close()
  c.exec(
    "PRAGMA short_column_names=OFF; PRAGMA full_column_names=OFF; CREATE TABLE t(id INTEGER PRIMARY KEY, abc TEXT, [current_date] TEXT); INSERT INTO t VALUES (1,'one','saved'),(2,'two','saved')",
  )
  let mut columns : Array[String] = []
  let t = @db.Table::new(
    name="t",
    id_column="id",
    columns=["id", "abc", "current_date"],
    decode=row => {
      columns[1] = "current_date"
      @db.row_text(row, "abc")
    },
  )
  columns = t.columns
  assert_eq(t.list(c), ["one", "two"])
  columns[1] = "abc"
  assert_eq(
    t.insert_validated(c, [("abc", @db.Text("three"))], validate=_ => {
      columns[1] = "current_date"
      []
    }),
    Ok("three"),
  )
}

///|
test "SQLite pair-table projection labels stay readable with expression naming" {
  let c = @db.Conn::memory()
  defer c.close()
  c.exec(
    "PRAGMA short_column_names=OFF; PRAGMA full_column_names=OFF; CREATE TABLE t(a INT,b INT,abc TEXT, PRIMARY KEY(a,b)); INSERT INTO t VALUES (1,2,'keep')",
  )
  let t = @db.Int64PairTable::new(
    name="t",
    first_key="a",
    second_key="b",
    columns=["a", "b", "abc"],
    decode=r => @db.row_text(r, "abc"),
  )
  assert_eq(t.find(c, (1L, 2L)), Some("keep"))
}
