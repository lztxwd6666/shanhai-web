///|
test "reject unsupported schemas before source generation" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE legacy (id TEXT PRIMARY KEY)")
  conn.exec(
    "CREATE TABLE computed (id INTEGER PRIMARY KEY, size ANY AS (1)) STRICT",
  )
  conn.exec(
    "CREATE TABLE compound (id INT, item INT, PRIMARY KEY(id, item)) STRICT",
  )
  conn.exec("CREATE TEMP TABLE temp_only (id INTEGER PRIMARY KEY) STRICT")
  let name = @codegen.RowTypeName::parse("Note").unwrap()
  for table in ["legacy", "computed", "compound", "temp_only"] {
    let rejected = try {
      ignore(@sqlite_codegen.render_table_source(conn, name, table~))
      false
    } catch {
      @sqlite_codegen.UnsupportedTable(_) if table == "legacy" ||
        table == "temp_only" => true
      @sqlite_codegen.UnsupportedColumn(_) if table == "computed" => true
      @sqlite_codegen.UnsupportedKey(_) if table == "compound" => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "SQLite table codegen supports keyword and literal column names" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE \"select\" (id INTEGER PRIMARY KEY, \"where\" TEXT, current_timestamp TEXT) STRICT;",
  )
  let name = @codegen.RowTypeName::parse("QuotedNote").unwrap()
  let columns : Array[@codegen.ColumnSpec] = [
    { name: "id", kind: Integer, nullable: false, },
    { name: "where", kind: Text, nullable: true, },
    { name: "current_timestamp", kind: Text, nullable: true, },
  ]
  assert_eq(
    @sqlite_codegen.render_table_source(conn, name, table="select"),
    @codegen.render_table_model_source(
      name,
      table="main.select",
      key="id",
      columns[:],
    ),
  )
}

///|
test "SQLite integer pair model supports literal keys and keyword projections" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE pair (current_date INT, \"select\" TEXT, item INT, PRIMARY KEY(\"current_date\", item)) STRICT, WITHOUT ROWID;",
  )
  let name = @codegen.RowTypeName::parse("Pair").unwrap()
  let columns : Array[@codegen.ColumnSpec] = [
    { name: "current_date", kind: Integer, nullable: false, },
    { name: "select", kind: Text, nullable: true, },
    { name: "item", kind: Integer, nullable: false, },
  ]
  assert_eq(
    @sqlite_codegen.render_table_source(conn, name, table="pair"),
    @codegen.render_int64_pair_model_source(
      name,
      table="main.pair",
      first_key="current_date",
      second_key="item",
      columns[:],
    ),
  )
}

///|
test "SQLite codegen resolves main despite an ordinary same-name TEMP table" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL) STRICT",
  )
  let name = @codegen.RowTypeName::parse("Note").unwrap()
  let expected = @sqlite_codegen.render_table_source(conn, name, table="notes")
  conn.exec("CREATE TEMP TABLE NOTES (scratch TEXT NOT NULL) STRICT")
  assert_eq(
    @sqlite_codegen.render_table_source(conn, name, table="notes"),
    expected,
  )
}

///|
test "SQLite table codegen validates the name declared in the catalog" {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE MixedNotes (id INTEGER PRIMARY KEY) STRICT;" +
    "CREATE TABLE OrderLines (item INT, line INT, PRIMARY KEY(item,line)) STRICT, WITHOUT ROWID;" +
    "CREATE TABLE notes (id INTEGER PRIMARY KEY) STRICT",
  )
  let name = @codegen.RowTypeName::parse("Note").unwrap()
  for
    (requested, invalid) in [
      ("mixednotes", "main.MixedNotes"),
      ("orderlines", "main.OrderLines"),
      ("MixedNotes", "main.MixedNotes"),
      ("NOTES", "main.NOTES"),
    ] {
    let rejected = try {
      ignore(@sqlite_codegen.render_table_source(conn, name, table=requested))
      None
    } catch {
      @codegen.TableModelError::InvalidTable(label) => Some(label)
      other => raise other
    }
    assert_eq(rejected, Some(invalid))
  }
}
